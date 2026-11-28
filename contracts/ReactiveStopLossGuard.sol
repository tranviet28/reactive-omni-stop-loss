// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IReactiveSystem {
    function subscribe(
        uint256 chainId,
        address contractAddress,
        uint256 topic0,
        uint256 topic1,
        uint256 topic2,
        uint256 topic3
    ) external;
}

/// @title OriginPriceFeed
/// @notice Deployed on Origin chain (Base Sepolia / Unichain Sepolia) to emit low-latency price ticks.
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
/// @notice Deployed on Destination chain; executes atomic Stop-Loss / Take-Profit callbacks from Reactive Network.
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

    constructor(address _callbackProxy) {
        require(_callbackProxy != address(0), "zero proxy");
        owner = msg.sender;
        reactiveCallbackProxy = _callbackProxy;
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

    function executeProtection(uint256 orderId, uint256 execPriceE8) external nonReentrant {
        require(msg.sender == reactiveCallbackProxy, "only reactive proxy");
        Order storage o = orders[orderId];
        require(o.active, "inactive order");
        require(execPriceE8 <= o.stopLossE8 || execPriceE8 >= o.takeProfitE8, "threshold not met");
        o.active = false;
        string memory kind = execPriceE8 <= o.stopLossE8 ? "STOP_LOSS" : "TAKE_PROFIT";
        emit ProtectionExecuted(orderId, execPriceE8, kind);
    }
}

/// @title ReactiveStopLossManager
/// @notice Deployed on Reactive Lasna Testnet (Chain ID 5318007); replaces off-chain keeper bots.
contract ReactiveStopLossManager {
    address public constant SYSTEM_CONTRACT = 0x8888888888888888888888888888888888888888;
    uint256 public constant PRICE_UPDATED_TOPIC0 = uint256(keccak256("PriceUpdated(address,uint256,uint64)"));
    uint256 public constant MAX_RULES_PER_PAIR = 32;

    event Callback(uint256 indexed chainId, address indexed _contract, uint64 indexed gasLimit, bytes payload);
    event RuleArmed(uint256 indexed ruleId, address indexed pair, uint256 stopLossE8, uint256 takeProfitE8);
    event RuleDisarmed(uint256 indexed ruleId);

    struct GuardRule {
        uint256 destChainId;
        address destVault;
        uint256 orderId;
        address pair;
        uint256 stopLossE8;
        uint256 takeProfitE8;
        bool armed;
    }

    address public owner;
    uint256 public originChainId;
    address public originFeed;
    GuardRule[] public rules;
    mapping(address => uint256[]) private rulesByPair;

    constructor(uint256 _originChainId, address _originFeed) {
        require(_originFeed != address(0), "zero feed");
        owner = msg.sender;
        originChainId = _originChainId;
        originFeed = _originFeed;
    }

    function subscribeFeed() external {
        require(msg.sender == owner, "only owner");
        IReactiveSystem(SYSTEM_CONTRACT).subscribe(
            originChainId,
            originFeed,
            PRICE_UPDATED_TOPIC0,
            type(uint256).max,
            type(uint256).max,
            type(uint256).max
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

    function react(address pair, uint256 priceE8) external {
        require(msg.sender == SYSTEM_CONTRACT || msg.sender == owner, "unauthorized");
        uint256[] storage ids = rulesByPair[pair];
        for (uint256 i = 0; i < ids.length; i++) {
            GuardRule storage r = rules[ids[i]];
            if (!r.armed) continue;
            if (priceE8 <= r.stopLossE8 || priceE8 >= r.takeProfitE8) {
                r.armed = false;
                bytes memory payload = abi.encodeWithSignature(
                    "executeProtection(uint256,uint256)",
                    r.orderId,
                    priceE8
                );
                emit Callback(r.destChainId, r.destVault, 350_000, payload);
            }
        }
    }
}
