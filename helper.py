#!/usr/bin/env python3
"""Entry point of the Tresorit plugin's helper (contracts §2).

Run as `python3 -I helper.py …`. `-I` leaves this script's directory off
`sys.path`, so it is added here before `tresorit_helper` is imported.
"""

import os
import sys

sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))

from tresorit_helper.main import main  # noqa: E402

if __name__ == "__main__":
    sys.exit(main())
