"""Read the two Git pins, or verify one checked-out app against the server.

docs/mobile/companions.json contains exactly {"ios": "<full SHA>", "android": "<full SHA>"}.
The workflow, not the manifest, defines the repositories to be checked out.
Run from the server root, e.g. python3 dev/mobile_companions.py ios ../metriowl-ios.
"""

import argparse
import json
from pathlib import Path
import re
import subprocess
import sys


CONTRACTS = {
    "ios": ("Contract/operations.txt", "Contract/push-vectors.json"),
    "android": ("contract/operations.txt", "core/src/test/resources/push-vectors.json"),
}


def read_pins(manifest):
    def unique_keys(pairs):
        values = dict(pairs)
        if len(values) != len(pairs):
            raise ValueError("Duplicate key in companion pins")
        return values

    pins = json.loads(manifest.read_text(encoding="utf-8"), object_pairs_hook=unique_keys)
    if not isinstance(pins, dict) or pins.keys() != CONTRACTS.keys():
        raise ValueError("Expected exactly the ios and android pins")
    for platform, value in pins.items():
        if not isinstance(value, str) or not re.fullmatch(r"[a-f0-9]{40}", value) or value == "0" * 40:
            raise ValueError(f"{platform}: expected a full lowercase commit SHA")
    return pins


def verify_checkout(platform, pin, client, contract):
    head = subprocess.check_output(
        ["git", "-C", str(client), "rev-parse", "--verify", "HEAD"], text=True
    ).strip()
    if head != pin:
        raise ValueError(f"{platform}: checkout does not match the pinned commit")
    for relative in CONTRACTS[platform]:
        copy = client / relative
        if not copy.resolve().is_relative_to(client.resolve()) or copy.is_symlink():
            raise ValueError(f"{platform}: unexpected contract symlink")
        if copy.read_bytes() != (contract / copy.name).read_bytes():
            raise ValueError(f"{platform}: {relative} does not match docs/mobile/{copy.name}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("platform", choices=CONTRACTS)
    parser.add_argument("checkout", type=Path, nargs="?")
    args = parser.parse_args()
    contract = Path(__file__).resolve().parents[1] / "docs" / "mobile"
    pin = read_pins(contract / "companions.json")[args.platform]
    if args.checkout:
        verify_checkout(args.platform, pin, args.checkout, contract)
    else:
        # The only admissible workflow output is a single, fully validated SHA.
        print(f"sha={pin}")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        sys.exit(f"Companion verification failed: {error}")
