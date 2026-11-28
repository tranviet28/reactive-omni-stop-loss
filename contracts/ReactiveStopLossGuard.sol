// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IPayable {
    receive() external payable;
    function debt(address _contract) external view returns (uint256);
}

interface ISystemContract is IPayable {
    enum CallbackVersion {
        V_1_0
    }

    struct CallbackConfiguration_V_1_0 {
        uint256 chainId;
        address recipient;
        uint64 gasLimit;
        bytes payload;
    }

    function subscribe(
        uint256 chain_id,
        address _contract,
        uint256 topic_0,
        uint256 topic_1,
        uint256 topic_2,
        uint256 topic_3
    ) external;

    function requestCallbackV_1_0(CallbackConfiguration_V_1_0 memory config_) external;
}

interface IReactive {
    struct LogRecord {
        uint256 chain_id;
        address _contract;
        uint256 topic_0;
        uint256 topic_1;
        uint256 topic_2;
        uint256 topic_3;
        bytes data;
        uint256 block_number;
        uint256 op_code;
        uint256 block_hash;
        uint256 tx_hash;
        uint256 log_index;
    }

    event Callback(
        uint256 indexed chain_id,
        address indexed _contract,
        uint64 indexed gas_limit,
        bytes payload
    );

    function react(LogRecord calldata log) external;
}

/// @title OriginPriceFeed
/// @notice Deployed on Origin chain (Ethereum Sepolia 11155111 / Base Sepolia 84532) to emit price ticks.
contract OriginPriceFeed {
    event PriceUpdated(address indexed pair, uint256 priceE8, uint64 timestamp);

    address public owner;
    mapping(address => uint256) public latestPriceE8;

    constructor() {
        owner = msg.sender;
    }

    function pushPrice(address pair, uint256 priceE8) external {
        require(msg.sender == owner, "only owner");
        require(pair != address(0), "zero pair");
        require(priceE8 > 0, "invalid price");
        latestPriceE8[pair] = priceE8;
        emit PriceUpdated(pair, priceE8, uint64(block.timestamp));
    }
}

/// @title DestinationVault
/// @notice Deployed on Destination chain; verifies Reactive Callback Proxy + RVM ID and settles Stop-Loss / Take-Profit.
contract DestinationVault {
    struct Order {
        address owner;
        address pair;
        uint256 amount;
        uint256 stopLossE8;
        uint256 takeProfitE8;
        bool active;
    }

    event OrderCreated(uint256 indexed orderId, address indexed owner, address indexed pair, uint256 stopLossE8, uint256 takeProfitE8);
    event OrderCancelled(uint256 indexed orderId, address indexed owner);
    event ProtectionExecuted(uint256 indexed orderId, uint256 execPriceE8, string triggerType);
    event CallbackProxyUpdated(address indexed oldProxy, address indexed newProxy);

    address public owner;
    address public immutable rvmId;
    address public reactiveCallbackProxy;
    uint256 public nextOrderId = 1;
    uint256 private locked = 1;
    mapping(uint256 => Order) public orders;

    modifier nonReentrant() {
        require(locked == 1, "reentrancy");
        locked = 2;
        _;
        locked = 1;
    }

    constructor(address _callbackProxy, address _callbackSender) payable {
        require(_callbackProxy != address(0) && _callbackSender != address(0), "zero address");
        owner = msg.sender;
        rvmId = _callbackSender;
        reactiveCallbackProxy = _callbackProxy;
    }

    receive() external payable {}

    function pay(uint256 amount) external {
        require(msg.sender == reactiveCallbackProxy, "only reactive proxy");
        require(address(this).balance >= amount, "insufficient funds");
        if (amount > 0) {
            (bool ok,) = payable(msg.sender).call{value: amount}("");
            require(ok, "pay failed");
        }
    }

    function coverDebt() external {
        uint256 d = IPayable(payable(reactiveCallbackProxy)).debt(address(this));
        require(address(this).balance >= d, "insufficient funds");
        if (d > 0) {
            (bool ok,) = payable(reactiveCallbackProxy).call{value: d}("");
            require(ok, "debt transfer failed");
        }
    }

    function setCallbackProxy(address _newProxy) external {
        require(msg.sender == owner, "only owner");
        require(_newProxy != address(0), "zero proxy");
        emit CallbackProxyUpdated(reactiveCallbackProxy, _newProxy);
        reactiveCallbackProxy = _newProxy;
    }

    function createOrder(address pair, uint256 amount, uint256 stopLossE8, uint256 takeProfitE8) external returns (uint256 orderId) {
        require(pair != address(0), "zero pair");
        require(amount > 0, "zero amount");
        require(stopLossE8 > 0 && stopLossE8 < takeProfitE8, "invalid bounds");
        orderId = nextOrderId++;
        orders[orderId] = Order({
            owner: msg.sender,
            pair: pair,
            amount: amount,
            stopLossE8: stopLossE8,
            takeProfitE8: takeProfitE8,
            active: true
        });
        emit OrderCreated(orderId, msg.sender, pair, stopLossE8, takeProfitE8);
    }

    function cancelOrder(uint256 orderId) external {
        Order storage o = orders[orderId];
        require(msg.sender == o.owner, "only order owner");
        require(o.active, "inactive order");
        o.active = false;
        emit OrderCancelled(orderId, msg.sender);
    }

    /// @notice Invoked by destination Callback Proxy; first 160 bits carry overwritten RVM ID.
    function executeProtection(address senderRvmId, uint256 orderId, uint256 execPriceE8) external nonReentrant {
        require(msg.sender == reactiveCallbackProxy, "only reactive proxy");
        require(senderRvmId == rvmId, "only authorized RVM");
        Order storage o = orders[orderId];
        require(o.active, "inactive order");
        require(execPriceE8 <= o.stopLossE8 || execPriceE8 >= o.takeProfitE8, "threshold not met");
        o.active = false;
        string memory kind = execPriceE8 <= o.stopLossE8 ? "STOP_LOSS" : "TAKE_PROFIT";
        emit ProtectionExecuted(orderId, execPriceE8, kind);
    }
}

/// @title ReactiveStopLossManager
/// @notice Deployed on Reactive Lasna Testnet (Chain ID 5318007); subscribes via SYSTEM (0x8888...8888) and dispatches cross-chain callbacks.
contract ReactiveStopLossManager is IReactive {
    address public constant SERVICE_ADDR = 0x8888888888888888888888888888888888888888;
    uint256 public constant REACTIVE_IGNORE = 0xa65f96fc951c35ead38878e0f0b7a3c744a6f5ccc1476b313353ce31712313ad;
    uint256 public constant PRICE_UPDATED_TOPIC0 = uint256(keccak256("PriceUpdated(address,uint256,uint64)"));
    uint256 public constant ORDER_CREATED_TOPIC0 = uint256(keccak256("OrderCreated(uint256,address,address,uint256,uint256)"));
    uint256 public constant MAX_RULES_PER_PAIR = 32;
    uint64 public constant CALLBACK_GAS_LIMIT = 1_000_000;

    event RuleArmed(uint256 indexed ruleId, address indexed pair, uint256 stopLossE8, uint256 takeProfitE8);
    event RuleDisarmed(uint256 indexed ruleId);
    event DestinationConfigured(uint256 indexed destChainId, address indexed destVault);

    struct GuardRule {
        uint256 destChainId;
        address destVault;
        uint256 orderId;
        address pair;
        uint256 stopLossE8;
        uint256 takeProfitE8;
        bool armed;
    }

    bool public immutable vm;
    address public owner;
    uint256 public originChainId;
    address public originFeed;
    uint256 public defaultDestChainId;
    address public defaultDestVault;
    GuardRule[] public rules;
    mapping(address => uint256[]) private rulesByPair;

    modifier rnOnly() {
        require(!vm, "Reactive Network only");
        _;
    }

    modifier onlySystem() {
        require(vm || msg.sender == SERVICE_ADDR, "NotAuthorized");
        _;
    }

    constructor(uint256 _originChainId, address _originFeed, uint256 _destChainId, address _destVault) payable {
        require(_originFeed != address(0), "zero origin feed");
        owner = msg.sender;
        originChainId = _originChainId;
        originFeed = _originFeed;
        defaultDestChainId = _destChainId;
        defaultDestVault = _destVault;

        uint256 size;
        assembly { size := extcodesize(0x8888888888888888888888888888888888888888) }
        vm = size == 0;

        if (!vm) {
            ISystemContract(payable(SERVICE_ADDR)).subscribe(
                _originChainId,
                _originFeed,
                PRICE_UPDATED_TOPIC0,
                REACTIVE_IGNORE,
                REACTIVE_IGNORE,
                REACTIVE_IGNORE
            );
            if (_destVault != address(0)) {
                ISystemContract(payable(SERVICE_ADDR)).subscribe(
                    _destChainId,
                    _destVault,
                    ORDER_CREATED_TOPIC0,
                    REACTIVE_IGNORE,
                    REACTIVE_IGNORE,
                    REACTIVE_IGNORE
                );
            }
        }
    }

    receive() external payable {}

    function configureDestination(uint256 _destChainId, address _destVault) external {
        require(msg.sender == owner, "only owner");
        require(_destVault != address(0), "zero vault");
        defaultDestChainId = _destChainId;
        defaultDestVault = _destVault;
        if (!vm) {
            ISystemContract(payable(SERVICE_ADDR)).subscribe(
                _destChainId,
                _destVault,
                ORDER_CREATED_TOPIC0,
                REACTIVE_IGNORE,
                REACTIVE_IGNORE,
                REACTIVE_IGNORE
            );
        }
        emit DestinationConfigured(_destChainId, _destVault);
    }

    function getRuleCount() external view returns (uint256) {
        return rules.length;
    }

    function pay(uint256 amount) external {
        require(msg.sender == SERVICE_ADDR, "authorized sender only");
        require(address(this).balance >= amount, "insufficient funds");
        if (amount > 0) {
            (bool ok,) = payable(msg.sender).call{value: amount}("");
            require(ok, "pay failed");
        }
    }

    function coverDebt() external {
        uint256 d = IPayable(payable(SERVICE_ADDR)).debt(address(this));
        require(address(this).balance >= d, "insufficient funds");
        if (d > 0) {
            (bool ok,) = payable(SERVICE_ADDR).call{value: d}("");
            require(ok, "debt transfer failed");
        }
    }

    function subscribeFeed() external rnOnly {
        require(msg.sender == owner, "only owner");
        ISystemContract(payable(SERVICE_ADDR)).subscribe(
            originChainId,
            originFeed,
            PRICE_UPDATED_TOPIC0,
            REACTIVE_IGNORE,
            REACTIVE_IGNORE,
            REACTIVE_IGNORE
        );
    }

    function armRule(
        uint256 destChainId,
        address destVault,
        uint256 orderId,
        address pair,
        uint256 stopLossE8,
        uint256 takeProfitE8
    ) external returns (uint256 ruleId) {
        require(msg.sender == owner, "only owner");
        require(destVault != address(0) && pair != address(0), "zero address");
        require(stopLossE8 > 0 && stopLossE8 < takeProfitE8, "invalid bounds");
        require(rulesByPair[pair].length < MAX_RULES_PER_PAIR, "pair rule cap reached");
        ruleId = rules.length;
        rules.push(GuardRule(destChainId, destVault, orderId, pair, stopLossE8, takeProfitE8, true));
        rulesByPair[pair].push(ruleId);
        emit RuleArmed(ruleId, pair, stopLossE8, takeProfitE8);
    }

    function disarmRule(uint256 ruleId) external {
        require(msg.sender == owner, "only owner");
        require(ruleId < rules.length, "invalid ruleId");
        rules[ruleId].armed = false;
        emit RuleDisarmed(ruleId);
    }

    /// @inheritdoc IReactive
    function react(LogRecord calldata log) external onlySystem {
        if (log._contract == defaultDestVault && log.topic_0 == ORDER_CREATED_TOPIC0) {
            uint256 orderId = log.topic_1;
            address pair = address(uint160(log.topic_3));
            (uint256 stopLossE8, uint256 takeProfitE8) = abi.decode(log.data, (uint256, uint256));
            if (rulesByPair[pair].length < MAX_RULES_PER_PAIR) {
                uint256 ruleId = rules.length;
                rules.push(GuardRule(defaultDestChainId, defaultDestVault, orderId, pair, stopLossE8, takeProfitE8, true));
                rulesByPair[pair].push(ruleId);
                emit RuleArmed(ruleId, pair, stopLossE8, takeProfitE8);
            }
            return;
        }

        if (log._contract == originFeed && log.topic_0 == PRICE_UPDATED_TOPIC0) {
            address pair = address(uint160(log.topic_1));
            (uint256 priceE8,) = abi.decode(log.data, (uint256, uint64));
            uint256[] storage ids = rulesByPair[pair];
            for (uint256 i = 0; i < ids.length; i++) {
                GuardRule storage r = rules[ids[i]];
                if (!r.armed) continue;
                if (priceE8 <= r.stopLossE8 || priceE8 >= r.takeProfitE8) {
                    r.armed = false;
                    bytes memory payload = abi.encodeWithSignature(
                        "executeProtection(address,uint256,uint256)",
                        address(0),
                        r.orderId,
                        priceE8
                    );
                    if (vm) {
                        emit Callback(r.destChainId, r.destVault, CALLBACK_GAS_LIMIT, payload);
                    } else {
                        ISystemContract(payable(SERVICE_ADDR)).requestCallbackV_1_0(
                            ISystemContract.CallbackConfiguration_V_1_0({
                                chainId: r.destChainId,
                                recipient: r.destVault,
                                gasLimit: CALLBACK_GAS_LIMIT,
                                payload: payload
                            })
                        );
                    }
                }
            }
        }
    }
}
