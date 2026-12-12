"""The bundled Carve snippet lexer follows the 0.2.1 arrow spellings."""

import sys
from pathlib import Path

from pygments import lex
from pygments.token import Operator

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))
from carve_lexer import CarveLexer  # noqa: E402

source = "<=> <---> <--- ---> <===> <=== ===>\n"
tokens = [(kind, value) for kind, value in lex(source, CarveLexer()) if value.strip()]
assert tokens[0][1] == "<=>" and tokens[0][0] not in Operator, tokens
assert [value for kind, value in tokens if kind in Operator] == [
    "<--->", "<---", "--->", "<===>", "<===", "===>"
], tokens
print("Carve 0.2.1 arrows are highlighted correctly")
