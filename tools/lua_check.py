"""Style audit and same-behavior check for the mods' Lua code.

python tools/lua_check.py audit [--detail] [file ...]
    Reports, per file (default: every mod and helper source):
    - lines holding several statements (a one-line guard "if ... then return/break end" is allowed)
    - names that don't say what they hold: one letter, letter + digit, vague words, abbreviations
      (allowed: _ (unused), H (the helpers), x/y/z (coordinates), i/j as numeric for counters,
      ok/err (pcall results), args/retval (sdk hook arguments))
    - lines over 110 characters, not counting the text inside string literals
    The generated helper block in mods ("-- #helpers" ... "-- #end helpers") is skipped:
    it is audited in tools/helpers.

python tools/lua_check.py same [--rev REV] [--game main|beta] [file ...]
    Proves a cleanup changed only the writing: compiles the file as it is in REV (default HEAD)
    and as it is now, inside the running game (tools/ref.ps1 exec), and compares the bytecode
    without debug info (string.dump(fn, true)) and without the functions' line numbers. Local
    names, line breaks, comments and indentation are not in it; any change to logic, constants
    or field names is. A difference is reported with the function's lines in the new version.
    Needs the game running with the bridge installed.
"""
import os
import re
import subprocess
import sys
import tempfile
from collections import defaultdict

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
MAX_WIDTH = 110

KEYWORDS = {
    "and", "break", "do", "else", "elseif", "end", "false", "for", "function", "goto", "if", "in",
    "local", "nil", "not", "or", "repeat", "return", "then", "true", "until", "while",
}
# words that can end an expression or a statement
EXPRESSION_END_WORDS = {"end", "true", "false", "nil", "break"}
# keywords that can start a statement
STATEMENT_START_WORDS = {"local", "return", "if", "for", "while", "repeat", "function", "break", "goto"}
# after these the next token starts a statement
BLOCK_OPENERS = {"then", "do", "else", "repeat", ";"}
BLOCK_CLOSERS = {"end", "until", "elseif", "else"}

ALLOWED_NAMES = {"_", "H", "x", "y", "z", "ok", "err", "args", "retval"}
COUNTER_NAMES = {"i", "j"}
VAGUE_NAMES = {
    "data", "info", "obj", "object", "tmp", "temp", "val", "value", "ret", "res", "result", "item",
    "thing", "stuff", "foo", "bar", "arr", "lst", "tbl", "str", "num", "cnt", "misc", "util",
}
ABBREVIATIONS = {
    "wp", "wps", "cmd", "td", "rsc", "func", "fn", "fr", "idx", "ptr", "dir", "acc", "inc", "rot",
    "comp", "fs", "fmt", "opts", "addr", "tid", "idpp", "okv", "skey", "col", "seq", "cfg", "msg",
    "btn", "len", "cb", "pos", "vec", "mgr", "ctrl", "ctx", "dst", "src", "prev", "cur", "tmr",
    "lyr", "mot", "tbl", "elem", "el", "attr", "param", "params", "def", "ref", "sub", "fmt",
}

TOKEN = re.compile(r"""
    (?P<long_comment>--\[(?P<eq1>=*)\[.*?\](?P=eq1)\]) |
    (?P<comment>--[^\n]*) |
    (?P<long_string>\[(?P<eq2>=*)\[.*?\](?P=eq2)\]) |
    (?P<string>"(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*') |
    (?P<number>0[xX][0-9a-fA-F]+|\d+\.?\d*(?:[eE][+-]?\d+)?|\.\d+) |
    (?P<name>[A-Za-z_][A-Za-z0-9_]*) |
    (?P<op>\.\.\.|\.\.|==|~=|<=|>=|::|//|<<|>>|[-+*/%^#&~|<>=(){}\[\];:,.]) |
    (?P<newline>\n) |
    (?P<space>[ \t\r]+)
""", re.S | re.X)


def default_files():
    autorun = os.path.join(REPO, "reframework", "autorun")
    helpers = os.path.join(REPO, "tools", "helpers")
    files = [os.path.join(autorun, name) for name in sorted(os.listdir(autorun)) if name.endswith(".lua")]
    files += [os.path.join(helpers, name) for name in sorted(os.listdir(helpers)) if name.endswith(".lua")]
    return files


def read_source(path):
    with open(path, encoding="utf-8") as file:
        return file.read().replace("\r\n", "\n")


def tokenize(text):
    """(kind, value, line) of every token except spaces and comments; strings are one token"""
    line = 1
    position = 0
    while position < len(text):
        match = TOKEN.match(text, position)
        if not match:
            raise SyntaxError(f"cannot read line {line}: {text[position:position + 20]!r}")
        kind = match.lastgroup
        if kind in ("eq1", "eq2"):
            kind = "long_comment" if match.group("long_comment") else "long_string"
        value = match.group(0)
        if kind not in ("space", "comment", "long_comment", "newline"):
            yield kind, value, line
        line += value.count("\n")
        position = match.end()


def generated_lines(lines):
    """line numbers of the generated helper block of a mod"""
    generated = set()
    inside = False
    for number, text in enumerate(lines, 1):
        if text.startswith("-- #helpers"):
            inside = True
        if inside:
            generated.add(number)
        if text.startswith("-- #end helpers"):
            inside = False
    return generated


def ends_expression(kind, value):
    if kind in ("number", "string", "long_string", "label"):
        return True
    if kind == "name":
        return value not in KEYWORDS or value in EXPRESSION_END_WORDS
    return value in (")", "]", "}", "...")


def starts_statement(kind, value):
    if kind == "name":
        return value not in KEYWORDS or value in STATEMENT_START_WORDS
    return kind == "label"


def is_guard(line_tokens):
    """if <condition> then return/break/goto ... end, with nothing else on the line"""
    values = [value for _, value, _ in line_tokens]
    if values[0] != "if" or values[-1] != "end" or values.count("then") != 1:
        return False
    if any(value in ("if", "else", "elseif", "function", "do") for value in values[1:]):
        return False
    after_then = values[values.index("then") + 1]
    return after_then in ("return", "break", "goto")


def merge_labels(tokens):
    """a goto label ::name:: is one statement"""
    merged = []
    index = 0
    while index < len(tokens):
        if tokens[index][1] == "::" and index + 2 < len(tokens) and tokens[index + 2][1] == "::":
            merged.append(("label", "::" + tokens[index + 1][1] + "::", tokens[index][2]))
            index += 3
        else:
            merged.append(tokens[index])
            index += 1
    return merged


def several_statements(tokens):
    """line -> number of statements, for lines holding more than one"""
    tokens = merge_labels(tokens)
    extra = defaultdict(int)
    tokens_by_line = defaultdict(list)
    previous = None
    for token in tokens:
        kind, value, line = token
        tokens_by_line[line].append(token)
        if previous is not None and previous[2] == line:
            previous_kind, previous_value, _ = previous
            if previous_value in BLOCK_OPENERS and value not in BLOCK_CLOSERS:
                extra[line] += 1
            elif ends_expression(previous_kind, previous_value) and starts_statement(kind, value):
                extra[line] += 1
        previous = token
    return {
        line: count + 1 for line, count in extra.items()
        if not (count == 1 and is_guard(tokens_by_line[line]))
    }


def declared_names(tokens):
    """name -> [(line, how)] for locals, local functions, parameters and loop variables"""
    names = defaultdict(list)
    for index, (kind, value, line) in enumerate(tokens):
        if value == "local":
            position = index + 1
            if position < len(tokens) and tokens[position][1] == "function":
                position += 1
                if position < len(tokens) and tokens[position][0] == "name":
                    names[tokens[position][1]].append((line, "local function"))
                continue
            while position < len(tokens) and tokens[position][0] == "name":
                names[tokens[position][1]].append((line, "local"))
                if position + 1 < len(tokens) and tokens[position + 1][1] == ",":
                    position += 2
                else:
                    break
        elif value == "function":
            position = index + 1
            while position < len(tokens) and tokens[position][1] != "(":
                position += 1
            position += 1
            while position < len(tokens) and tokens[position][1] != ")":
                if tokens[position][0] == "name":
                    names[tokens[position][1]].append((line, "parameter"))
                position += 1
        elif value == "for":
            position = index + 1
            numeric = position + 1 < len(tokens) and tokens[position + 1][1] == "="
            while position < len(tokens) and tokens[position][1] not in ("=", "in"):
                if tokens[position][0] == "name":
                    names[tokens[position][1]].append((line, "numeric for" if numeric else "for in"))
                position += 1
    return names


def name_problem(name, uses):
    if name in ALLOWED_NAMES:
        return None
    if name in COUNTER_NAMES:
        if all(how == "numeric for" for _, how in uses):
            return None
        return "counter name outside a numeric for"
    if len(name) == 1:
        return "one letter"
    if re.fullmatch(r"[A-Za-z]{1,2}\d", name):
        return "letter + digit"
    if name.lower() in VAGUE_NAMES:
        return "vague"
    if name.lower() in ABBREVIATIONS:
        return "abbreviation"
    return None


def code_width(text):
    """line length with the text inside string literals left out"""
    return len(re.sub(r'"(?:\\.|[^"\\])*"|\'(?:\\.|[^\'\\])*\'', '""', text))


def audit_file(path):
    text = read_source(path)
    lines = text.split("\n")
    generated = generated_lines(lines)
    tokens = [token for token in tokenize(text) if token[2] not in generated]
    statements = several_statements(tokens)
    names = {
        name: (problem, uses)
        for name, uses in declared_names(tokens).items()
        for problem in [name_problem(name, uses)] if problem
    }
    long_lines = [
        number for number, line in enumerate(lines, 1)
        if number not in generated and len(line) > MAX_WIDTH and code_width(line) > MAX_WIDTH
    ]
    return lines, statements, names, long_lines


def audit(arguments):
    detail = "--detail" in arguments
    files = [argument for argument in arguments if not argument.startswith("--")] or default_files()
    totals = [0, 0, 0]
    for path in files:
        lines, statements, names, long_lines = audit_file(path)
        name_uses = sum(len(uses) for _, uses in names.values())
        totals[0] += len(statements)
        totals[1] += name_uses
        totals[2] += len(long_lines)
        shown = os.path.relpath(path, REPO).replace("\\", "/")
        print(f"{shown}: {len(statements)} lines with several statements, "
              f"{name_uses} unclear names ({len(names)} distinct), {len(long_lines)} long lines")
        if not detail:
            continue
        for number in sorted(statements):
            print(f"  {number}: {statements[number]} statements: {lines[number - 1].strip()[:150]}")
        for name, (problem, uses) in sorted(names.items()):
            places = ", ".join(f"{line} {how}" for line, how in uses[:10])
            print(f"  name {name} ({problem}): {places}")
        for number in long_lines:
            print(f"  {number}: {len(lines[number - 1])} chars")
    print(f"total: {totals[0]} lines with several statements, {totals[1]} unclear names, "
          f"{totals[2]} long lines")
    return 0 if totals == [0, 0, 0] else 1


def long_bracket(text):
    level = 0
    while "]" + "=" * level + "]" in text:
        level += 1
    return "[" + "=" * level + "[\n", "]" + "=" * level + "]"


SAME_SCRIPT = r"""
local function bytecode(source)
    local chunk, problem = load(source, "=check")
    if not chunk then
        return "!" .. problem
    end
    local code = string.dump(chunk, true)
    return (code:gsub(".", function(character)
        return string.format("%%02x", character:byte())
    end))
end
return bytecode(%s) .. " " .. bytecode(%s)
"""


class Reader:
    """reads a Lua 5.4 bytecode dump (lundump.c)"""

    def __init__(self, data):
        self.data = data
        self.position = 0

    def byte(self):
        value = self.data[self.position]
        self.position += 1
        return value

    def raw(self, count):
        value = self.data[self.position:self.position + count]
        self.position += count
        return value

    def size(self):
        value = 0
        while True:
            part = self.byte()
            value = (value << 7) | (part & 0x7F)
            if part & 0x80:
                return value

    def string(self):
        length = self.size()
        return None if length == 0 else self.raw(length - 1)


def read_function(reader):
    """one function prototype; line numbers are kept apart, everything else is compared"""
    reader.string()  # source name (none when stripped)
    first_line = reader.size()
    last_line = reader.size()
    header = reader.raw(3)  # parameters, vararg, stack size
    code = [reader.raw(4) for _ in range(reader.size())]
    constants = []
    for _ in range(reader.size()):
        tag = reader.byte()
        if tag in (3, 19):  # integer, float
            constants.append((tag, reader.raw(8)))
        elif tag in (4, 20):  # short, long string
            constants.append((tag, reader.string()))
        else:  # nil, false, true
            constants.append((tag, None))
    upvalues = [reader.raw(3) for _ in range(reader.size())]
    children = [read_function(reader) for _ in range(reader.size())]
    for _ in range(2):  # line info, absolute line info: empty when stripped
        reader.raw(reader.size())
    for _ in range(2):  # local names, upvalue names: empty when stripped
        if reader.size():
            raise ValueError("bytecode is not stripped")
    return {
        "lines": (first_line, last_line), "header": header, "code": code,
        "constants": constants, "upvalues": upvalues, "children": children,
    }


def read_chunk(data):
    reader = Reader(data)
    reader.raw(31)  # signature, version, format, check data, sizes, check integer and float
    reader.byte()  # upvalues of the main function
    return read_function(reader)


def compare(before, after, path="main chunk"):
    """every difference, as text naming the function by its lines in the new version"""
    where = f"{path} (now lines {after['lines'][0]}-{after['lines'][1]}, " \
            f"was {before['lines'][0]}-{before['lines'][1]})"
    problems = []
    if before["header"] != after["header"]:
        problems.append(f"{where}: parameters or stack size differ")
    if before["code"] != after["code"]:
        changed = [index for index, (old, new) in enumerate(zip(before["code"], after["code"]))
                   if old != new]
        if len(before["code"]) != len(after["code"]):
            problems.append(f"{where}: {len(before['code'])} -> {len(after['code'])} instructions")
        elif changed:
            problems.append(f"{where}: instructions {[index + 1 for index in changed[:8]]} differ")
    if before["constants"] != after["constants"]:
        old_only = [value for _, value in before["constants"] if (_, value) not in after["constants"]]
        new_only = [value for _, value in after["constants"] if (_, value) not in before["constants"]]
        if old_only or new_only:
            problems.append(f"{where}: constants removed {old_only[:6]}, added {new_only[:6]}")
        else:
            problems.append(f"{where}: constants in another order")
    if before["upvalues"] != after["upvalues"]:
        problems.append(f"{where}: upvalues differ")
    if len(before["children"]) != len(after["children"]):
        problems.append(f"{where}: {len(before['children'])} -> {len(after['children'])} inner functions")
        return problems
    for index, (old, new) in enumerate(zip(before["children"], after["children"])):
        name = f"function {index + 1}" if path == "main chunk" else f"function {index + 1} in {path}"
        problems += compare(old, new, name)
    return problems


def same(arguments):
    revision = "HEAD"
    game = None
    files = []
    index = 0
    while index < len(arguments):
        if arguments[index] == "--rev":
            revision = arguments[index + 1]
            index += 2
        elif arguments[index] == "--game":
            game = arguments[index + 1]
            index += 2
        else:
            files.append(arguments[index])
            index += 1
    files = files or default_files()
    failed = 0
    for path in files:
        relative = os.path.relpath(os.path.abspath(path), REPO).replace("\\", "/")
        old = subprocess.run(["git", "-C", REPO, "show", f"{revision}:{relative}"],
                             capture_output=True, text=True, encoding="utf-8")
        if old.returncode != 0:
            print(f"{relative}: not in {revision}")
            continue
        before = old.stdout.replace("\r\n", "\n")
        after = read_source(path)
        quoted = []
        for source in (before, after):
            opening, closing = long_bracket(source)
            quoted.append(opening + source + closing)
        with tempfile.NamedTemporaryFile("w", suffix=".lua", delete=False, encoding="utf-8") as file:
            file.write(SAME_SCRIPT % (quoted[0], quoted[1]))
            script_path = file.name
        command = ["powershell", "-NoProfile", "-File", os.path.join(REPO, "tools", "ref.ps1"),
                   "exec", "-File", script_path]
        if game:
            command += ["-Game", game]
        try:
            result = subprocess.run(command, capture_output=True, text=True, encoding="utf-8",
                                    errors="replace")
        finally:
            os.unlink(script_path)
        match = re.search(r'=> "(.*)"', result.stdout, re.S)
        if not match:
            failed += 1
            print(f"{relative}: no answer from the game: {result.stdout.strip()[:300]}")
            continue
        old_code, new_code = match.group(1).split(" ", 1)
        if old_code.startswith("!") or new_code.startswith("!"):
            failed += 1
            which = "old version" if old_code.startswith("!") else "new version"
            problem = (old_code if old_code.startswith("!") else new_code)[1:]
            print(f"{relative}: {which} does not compile: {problem}")
            continue
        problems = compare(read_chunk(bytes.fromhex(old_code)), read_chunk(bytes.fromhex(new_code)))
        if problems:
            failed += 1
            print(f"{relative}: DIFFERENT")
            for problem in problems:
                print(f"  {problem}")
        else:
            print(f"{relative}: same ({len(new_code) // 2} bytes)")
    return 1 if failed else 0


def main():
    if len(sys.argv) < 2 or sys.argv[1] not in ("audit", "same"):
        print(__doc__)
        return 2
    if sys.argv[1] == "audit":
        return audit(sys.argv[2:])
    return same(sys.argv[2:])


if __name__ == "__main__":
    sys.exit(main())
