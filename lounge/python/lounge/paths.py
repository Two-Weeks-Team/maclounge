from pathlib import Path
import os

# Editable source checkout or installed wheel
pkg = Path(__file__).resolve()
ROOT = pkg.parents[2] if (pkg.parents[2] / "flows").is_dir() else pkg.parents[1]
DATA = ROOT / "python"
os.environ["LANGCHAIN_TRACING_V2"] = "false"
os.environ["LANGSMITH_TRACING"] = "false"
