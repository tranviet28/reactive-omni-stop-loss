"""Render a 50s 720p H.264 walkthrough demo video for Reactive Omni Stop-Loss Guard."""

from __future__ import annotations

import json
import shutil
import subprocess
from pathlib import Path
from PIL import Image, ImageDraw, ImageFont


def _load_font(size: int, bold: bool = False):
    candidates = [
        "C:/Windows/Fonts/consolab.ttf" if bold else "C:/Windows/Fonts/consola.ttf",
        "C:/Windows/Fonts/segoeui.ttf",
        "C:/Windows/Fonts/arial.ttf",
    ]
    for path in candidates:
        if Path(path).exists():
            return ImageFont.truetype(path, size=size)
    return ImageFont.load_default()


def _draw_slide(
    *,
    out_png: Path,
    badge: str,
    title: str,
    subtitle: str,
    lines: list[str],
    accent: tuple[int, int, int],
) -> None:
    w, h = 1280, 720
    img = Image.new("RGB", (w, h), (11, 15, 23))
    draw = ImageDraw.Draw(img)

    draw.rectangle([0, 0, w, 8], fill=accent)
    draw.rectangle([48, 44, 1232, 676], outline=(36, 48, 68), width=2, fill=(19, 26, 38))

    font_badge = _load_font(20, bold=True)
    font_title = _load_font(34, bold=True)
    font_sub = _load_font(20, bold=False)
    font_body = _load_font(19, bold=False)

    draw.rectangle([80, 76, 520, 114], fill=accent)
    draw.text((96, 84), badge, fill=(11, 15, 23), font=font_badge)
    draw.text((80, 134), title, fill=(248, 250, 252), font=font_title)
    draw.text((80, 186), subtitle, fill=(148, 163, 184), font=font_sub)

    draw.line([(80, 228), (1200, 228)], fill=(45, 60, 84), width=2)

    y = 260
    for line in lines:
        draw.text((84, y), line, fill=(226, 232, 240), font=font_body)
        y += 44

    draw.text(
        (80, 628),
        "Reactive Omni Buildathon  |  Track: Set It and Forget It  |  Sepolia (11155111) <-> Lasna (5318007)",
        fill=(100, 116, 139),
        font=_load_font(17),
    )
    img.save(out_png)


def build_demo_video(project_root: Path) -> Path:
    dep_path = project_root / "deployment.local.json"
    if dep_path.exists():
        dep = json.loads(dep_path.read_text(encoding="utf-8"))
    else:
        dep = {
            "callbackLatencyMs": 17182,
            "contracts": {
                "OriginPriceFeed": "0x1061c96e6a3e5E6f921A096C8996cC577C91f676",
                "DestinationVault": "0x7F62B52e133375B94eBbF24028E7B677D483b37e",
                "ReactiveStopLossManager": "0x9a6133cd9A386Ca7df82985FB3644A5bB337b94c",
            },
            "transactions": {
                "createOrder": "0x05fdaba42822e364facbec6de78b0978c97b41d3ee4d1cab7de861c30892a088",
                "originTriggerPushPrice": "0x909e385bd9de92008328b3681df7992cf7ee123805d3b6022ef6e31631028f6c",
                "destinationCallbackExecuted": "0x5f9193bec1d077f324d38be2a630ded302e3931c437ab459d7617c456a85dc01",
                "deployReactiveManager": "0xf4e588683328c1b9608491f36a870ee9397ab41f476aea1ea2e97fb57e566212",
                "fundLasnaReserves": "0xcd8e0a02f9c9b8c0f4cbe3904d217b9af1bbd2fa48da553c6fe4e67cfff1cd87",
                "fundSepoliaReserves": "0xb3dfe0e172909688756bdee4fd9d25b587096da4e4fd199ba6489068298cfabe",
            },
        }

    slides_dir = project_root / "demo" / "slides"
    slides_dir.mkdir(parents=True, exist_ok=True)

    c = dep["contracts"]
    txs = dep["transactions"]
    lat_s = f"{(dep.get('callbackLatencyMs') or 17182) / 1000:.2f}s"

    slides = [
        (
            "01_overview.png",
            "REACTIVE OMNI BUILDATHON",
            "Reactive Omni Stop-Loss Guard",
            "Zero-Keeper Cross-Chain Stop-Loss & Take-Profit Automation on Reactive v2",
            [
                "- Problem: Off-chain keeper bots miss flash crashes and add centralization risk",
                "- Solution: Event-driven reactive contract subscribing to price & order logs",
                "- Stack: Reactive Network v2 (SYSTEM 0x8888...8888 & requestCallbackV_1_0)",
                "- Chains: Ethereum Sepolia (11155111) <-> Reactive Lasna (5318007)",
                "- Measured End-to-End Cross-Chain Callback Settlement: " + lat_s,
            ],
            (56, 189, 248),
        ),
        (
            "02_architecture.png",
            "CROSS-CHAIN ARCHITECTURE",
            "OrderCreated Sync -> PriceUpdated -> Callback",
            "Three-Contract Reactive Pipeline with Bounded Rules & Dual Authentication",
            [
                "1. DestinationVault.createOrder() emits OrderCreated on Ethereum Sepolia",
                "2. ReactiveStopLossManager (Lasna) catches OrderCreated & arms GuardRule",
                "3. OriginPriceFeed.pushPrice() emits PriceUpdated on Origin (Sepolia)",
                "4. react() detects SL/TP breach & invokes SYSTEM.requestCallbackV_1_0()",
                "5. Sepolia Callback Proxy (0xAa14...23b4) executes Vault.executeProtection()",
            ],
            (245, 158, 11),
        ),
        (
            "03_deployed_contracts.png",
            "LIVE TESTNET CONTRACTS",
            "Verified Deployed Addresses",
            "Funded via SYSTEM.depositTo() (Lasna) & Callback Proxy depositTo() (Sepolia)",
            [
                f"- OriginPriceFeed (Sepolia): {c['OriginPriceFeed']}",
                f"- ReactiveManager (Lasna):   {c['ReactiveStopLossManager']}",
                f"- DestinationVault (Sepolia):{c['DestinationVault']}",
                f"- Lasna Reserve TX:   {txs['fundLasnaReserves']}",
                f"- Sepolia Reserve TX: {txs['fundSepoliaReserves']}",
            ],
            (34, 197, 94),
        ),
        (
            "04_live_trace.png",
            "LIVE FULL-LOOP EXECUTION",
            f"End-to-End Settlement in {lat_s}",
            "Order #1 ($2,400 Stop-Loss) Triggered by $2,320 Origin Price Push",
            [
                f"1. createOrder TX:    {txs['createOrder']}",
                "   -> Reactive Lasna getRuleCount() synced automatically from 0 to 1",
                f"2. pushPrice($2,320): {txs['originTriggerPushPrice']}",
                f"3. Callback Exec TX:  {txs['destinationCallbackExecuted']}",
                f"   -> ProtectionExecuted(orderId=1, STOP_LOSS) | Latency: {lat_s}",
            ],
            (16, 185, 129),
        ),
        (
            "05_security_tests.png",
            "SECURITY & VERIFICATION",
            "Hardened Auth, DoS Bounds & 2/2 Unit Tests",
            "Strict Dual Sender Checks, Reentrancy Mutex, and Deterministic Compilation",
            [
                "- onlySystem: Rejects react() unless msg.sender == 0x8888...8888",
                "- Vault Auth: Verifies Callback Proxy AND injected Reactive Manager address",
                "- Safety: nonReentrant lock + MAX_RULES_PER_PAIR = 32 DoS bound",
                "- Verification: node --test scripts/compile_and_test.mjs -> 2/2 PASS",
                "- Repo: https://github.com/tranviet28/reactive-omni-stop-loss",
            ],
            (168, 85, 247),
        ),
    ]

    ordered = []
    for fname, badge, title, sub, lines, color in slides:
        _draw_slide(
            out_png=slides_dir / fname,
            badge=badge,
            title=title,
            subtitle=sub,
            lines=lines,
            accent=color,
        )
        ordered.append(fname)

    ffmpeg = shutil.which("ffmpeg")
    if not ffmpeg:
        raise RuntimeError("ffmpeg not found on PATH")

    out_mp4 = project_root / "demo" / "reactive-omni-demo.mp4"
    concat_file = slides_dir / "slides.txt"
    concat_lines = []
    for fname in ordered:
        p = (slides_dir / fname).as_posix()
        concat_lines.append(f"file '{p}'")
        concat_lines.append("duration 10")
    concat_lines.append(f"file '{(slides_dir / ordered[-1]).as_posix()}'")
    concat_file.write_text("\n".join(concat_lines), encoding="utf-8")

    cmd = [
        ffmpeg,
        "-y",
        "-f",
        "concat",
        "-safe",
        "0",
        "-i",
        str(concat_file),
        "-vf",
        "fps=24,format=yuv420p",
        "-c:v",
        "libx264",
        "-crf",
        "23",
        "-movflags",
        "+faststart",
        str(out_mp4),
    ]
    subprocess.run(cmd, check=True, capture_output=True, text=True)
    shutil.rmtree(slides_dir, ignore_errors=True)
    return out_mp4


if __name__ == "__main__":
    root = Path(__file__).resolve().parents[1]
    mp4 = build_demo_video(root)
    print(f"Generated demo video: {mp4} ({mp4.stat().st_size} bytes)")
