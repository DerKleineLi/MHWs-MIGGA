"""Extract game API references from mod Lua files and emit a Lua checker for the dev bridge.

usage: python tools/api_check.py <out.lua> <mod.lua> [...]
Finds:
  sdk.find_type_definition("T")                      -> type T must exist
  sdk.find_type_definition("T"):get_method("M")      -> method M on T
  sdk.find_type_definition("T"):get_field("F")       -> field F on T
  local v = sdk.find_type_definition("T") ... v:get_method("M") / v:get_field("F")   (same file)
  sdk.get_managed_singleton("S")                     -> type S must exist (singleton may be nil at title)
  sdk.typeof("T")                                    -> type T must exist
"""
import re
import sys
from pathlib import Path

STR = r'"([^"]+)"'
re_inline = re.compile(r'sdk\.find_type_definition\(\s*' + STR + r'\s*\)\s*:\s*(get_method|get_field)\(\s*' + STR)
re_type = re.compile(r'sdk\.find_type_definition\(\s*' + STR + r'\s*\)')
re_assign = re.compile(r'(?:local\s+)?([A-Za-z_][\w\.]*)\s*=\s*sdk\.find_type_definition\(\s*' + STR + r'\s*\)\s*$', re.M)
re_singleton = re.compile(r'sdk\.get_managed_singleton\(\s*' + STR)
re_typeof = re.compile(r'sdk\.typeof\(\s*' + STR)


def lua_str(s):
    return '"' + s.replace('\\', '\\\\').replace('"', '\\"') + '"'


def main():
    out = Path(sys.argv[1])
    checks = []  # (file, line, kind, type, member)
    for p in sys.argv[2:]:
        path = Path(p)
        text = path.read_text(encoding="utf-8", errors="replace")
        name = path.name
        lines = text.splitlines()
        vars_ = {}
        for m in re_assign.finditer(text):
            vars_[m.group(1)] = m.group(2)
        for i, line in enumerate(lines, 1):
            if line.lstrip().startswith("--"):
                continue
            for m in re_inline.finditer(line):
                checks.append((name, i, "method" if m.group(2) == "get_method" else "field", m.group(1), m.group(3)))
            for m in re_type.finditer(line):
                checks.append((name, i, "type", m.group(1), ""))
            for m in re_singleton.finditer(line):
                checks.append((name, i, "type", m.group(1), ""))
            for m in re_typeof.finditer(line):
                checks.append((name, i, "type", m.group(1), ""))
            for var, t in vars_.items():
                for m in re.finditer(re.escape(var) + r'\s*:\s*(get_method|get_field)\(\s*' + STR, line):
                    checks.append((name, i, "method" if m.group(1) == "get_method" else "field", t, m.group(2)))
    seen = set()
    uniq = []
    for c in checks:
        key = (c[0], c[2], c[3], c[4])
        if key in seen:
            continue
        seen.add(key)
        uniq.append(c)

    body = ["local checks = {"]
    for f, ln, kind, t, mem in uniq:
        body.append(f"  {{{lua_str(f)}, {ln}, {lua_str(kind)}, {lua_str(t)}, {lua_str(mem)}}},")
    body.append("}")
    body.append(r'''
local bad, ok = 0, 0
for _, c in ipairs(checks) do
  local f, ln, kind, t, mem = c[1], c[2], c[3], c[4], c[5]
  local td = sdk.find_type_definition(t)
  local found
  if kind == "type" then found = td ~= nil
  elseif td == nil then found = false
  elseif kind == "method" then found = td:get_method(mem) ~= nil
  else
    -- fields may be inherited; walk parents
    local cur = td
    while cur ~= nil and not found do
      if cur:get_field(mem) ~= nil then found = true end
      cur = cur:get_parent_type()
    end
  end
  if found then ok = ok + 1 else
    bad = bad + 1
    print(string.format("MISSING %-6s %s:%d  %s%s", kind, f, ln, t, mem ~= "" and (" :: " .. mem) or ""))
  end
end
print(string.format("checked %d references: %d ok, %d missing", ok + bad, ok, bad))
''')
    out.write_text("\n".join(body), encoding="utf-8")
    print(f"{len(uniq)} unique references from {len(sys.argv) - 2} files -> {out}")


main()
