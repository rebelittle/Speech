# SPDX-License-Identifier: Apache-2.0
import sys
from pathlib import Path

# Lets tests import the server modules the same way the server script does.
sys.path.insert(0, str(Path(__file__).parent))
