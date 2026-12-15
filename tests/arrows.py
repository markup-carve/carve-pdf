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
overlong = [(kind, value) for kind, value in lex("<====>\n", CarveLexer()) if value.strip()]
assert not any(kind in Operator for kind, _ in overlong), overlong
adjacent = [(kind, value) for kind, value in lex("===>>\n", CarveLexer()) if value.strip()]
assert [value for kind, value in adjacent if kind in Operator] == ["===>"], adjacent
print("Carve 0.2.1 arrows are highlighted correctly")

# A comparison needs its own run, but only the shaft determines arrow length.
for spelling in ("!==", ">>=", ">=>", "<====>", "---->"):
    assert not any(kind in Operator for kind, _ in lex(spelling, CarveLexer())), spelling
for spelling in ("!=", "<=", ">=", "-->", "--->", "<==", "<===>"):
    assert [s for kind, s in lex(spelling, CarveLexer()) if kind in Operator] == [spelling]

for source, expected in (
    ("a -->!= b", ["-->", "!="]),
    ("!=<https://example.com>!=", ["!=", "!="]),
    ("!=<==", ["<=="]),
    ("!==>", ["==>"]),
):
    assert [s for kind, s in lex(source, CarveLexer()) if kind in Operator] == expected, source

separator = "=" * 80
assert [s for _, _, s in CarveLexer().get_tokens_unprocessed(separator)] == [separator]

for source in ("a *!=!=* b", "= x >>= z", "[!=!=](url)", "!=!missing"):
    assert not any(kind in Operator for kind, _ in lex(source, CarveLexer())), source
for source in ("a !=![alt](image.png)", "a !=!`code`", "a !=![alt][ref]"):
    assert (Operator, "!=") in list(lex(source, CarveLexer())), source

from pygments.token import Generic  # noqa: E402

for source, expected in (
    ("|=>= x |", [">="]),
    ("a !=![foo\nbar](image.png)", ["!="]),
    ("!=</#m.dot>!=", ["!=", "!="]),
):
    assert [s for kind, s in lex(source, CarveLexer()) if kind is Operator] == expected, source
for source, style in (("= x >>= z", Generic.Heading), ("*a >>= b*", Generic.Strong)):
    assert (style, ">=") in list(lex(source, CarveLexer())), source
