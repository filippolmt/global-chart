#!/usr/bin/env python3
"""Every schema property carries a non-empty description.

The schema is what a values author reads (ADR 0019): an IDE or an LLM shows the
`description` where the field is, while a values.yaml comment or the README is
somewhere else. A property without one is a property the author guesses
(issue #203).

The walk. Every entry of every `properties` map is a property, wherever the map
sits: the root, a `$defs`, an `allOf` branch, `items`, `then`. The walk
descends through the schema keywords check-closure-coverage.py names; `$ref` is
not followed, its target is walked where it is defined. A property is named by
its JSON pointer relative to `$defs` (`deployment/properties/image`), or from
the schema root (`properties/global`). A property under `if`, `then`, `else` or
`not` that refines one declared beside the condition (`strategy: false` for a
StatefulSet) is skipped: the declaration beside it carries the description. So
is a property it holds that refines one the declaration, its `$ref` resolved,
declares (`updateStrategy.rollingUpdate.partition: false` for a DaemonSet), and
one under a condition nested in a condition; a name declared nowhere is walked
(issue #215). Beside means in the same node: a condition inside an `allOf`
branch that refines the node holding the branch is walked (shortcut: no such
condition exists today; resolve the refinement through the branch when one
lands). A removed key (ADR 0022) is a property too: its description names the
replacement. The schema under `additionalProperties` or `patternProperties` is
a map's value, not a property: the map's own property describes it.

The baseline of the day the check arrived, the properties without one, emptied
and went away with issue #247: a property without a description fails.
tests/tools/schema-describe.py adds a batch of descriptions without
reformatting the schema.

Usage: check-schema-descriptions.py <schema file>
       check-schema-descriptions.py --self-test
"""
import importlib.util
import json
import pathlib
import sys

# The schema keywords and the pointer form have one home: check-closure-coverage.py.
spec = importlib.util.spec_from_file_location(
    "closure", pathlib.Path(__file__).parent / "bad-values" / "check-closure-coverage.py")
closure = importlib.util.module_from_spec(spec)
spec.loader.exec_module(closure)
SCHEMA_MAPS, SCHEMA_LISTS, SCHEMA_ONE, pointer = (
    closure.SCHEMA_MAPS, closure.SCHEMA_LISTS, closure.SCHEMA_ONE, closure.pointer)
CONDITIONS = {"if", "then", "else", "not"}


def declared_properties(node, root):
    """The properties node declares, its $ref resolved within root."""
    while isinstance(node, dict) and "$ref" in node:
        target = root
        for part in node["$ref"].lstrip("#/").split("/"):
            target = target[part]
        node = target
    return node.get("properties", {}) if isinstance(node, dict) else {}


def walk_properties(node, keys=(), refined=None, root=None):
    """Yield (keys, schema) for every property; keys is its full JSON path.
    refined: the properties a condition refines, declared (and described) beside it."""
    if not isinstance(node, dict):
        return
    refined, root = refined or {}, root or node
    for key, value in node.items():
        if key in SCHEMA_MAPS and isinstance(value, dict):
            for name, sub in value.items():
                if key == "properties" and name not in refined:
                    yield keys + (key, name), sub
                beside = declared_properties(refined.get(name), root) if key == "properties" else {}
                yield from walk_properties(sub, keys + (key, name), beside, root)
        elif key in SCHEMA_LISTS and isinstance(value, list):
            for i, sub in enumerate(value):
                yield from walk_properties(sub, keys + (key, i), root=root)
        elif key in SCHEMA_ONE:
            beside = {**node.get("properties", {}), **refined} if key in CONDITIONS else {}
            yield from walk_properties(value, keys + (key,), beside, root)


def undescribed(schema):
    out = set()
    for keys, sub in walk_properties(schema):
        desc = sub.get("description") if isinstance(sub, dict) else None
        if not (isinstance(desc, str) and desc.strip()):
            out.add(pointer(keys))
    return out


def self_test():
    schema = {
        "properties": {
            "a": {"type": "string", "description": "A."},
            "b": {"type": "string"},
            "c": {"type": "string", "description": "  "},
            "d": {"type": "object", "properties": {"e": {"$ref": "#/$defs/x"}}},
        },
        "$defs": {
            "x": {"description": "A $defs needs none: only properties do.", "type": "object",
                  "properties": {"f": {"description": "F."}},
                  "items": {"properties": {"g": {}}}},
            "y": {"allOf": [{"properties": {"h": {"description": ""}}}],
                  "then": {"properties": {"i": {"description": 1}}}},
            "z": {"properties": {"j": {"description": "J."}},
                  "if": {"properties": {"j": {"const": 1}}},
                  "then": {"properties": {"j": False, "k": {}}},
                  "else": {"properties": {"j": {"properties": {"l": {}}}}}},
            # a refinement of a nested property, through a $ref and a nested condition
            "w": {"properties": {"m": {"description": "M.", "$ref": "#/$defs/x"}},
                  "if": {"properties": {"m": {"const": 1}}},
                  "else": {"if": {"properties": {"m": {"const": 2}}},
                           "then": {"properties": {"m": {"properties": {"f": False, "n": False}}}}}},
        },
    }
    want = {"properties/b", "properties/c", "properties/d", "properties/d/properties/e",
            "x/items/properties/g", "y/allOf/0/properties/h", "y/then/properties/i", "z/then/properties/k",
            "z/else/properties/j/properties/l", "w/else/then/properties/m/properties/n"}
    got = undescribed(schema)
    assert got == want, f"undescribed: got {sorted(got)}, want {sorted(want)}"
    print("    OK: self-test")


def main(argv):
    if argv == ["--self-test"]:
        return self_test()
    if len(argv) != 1:
        sys.exit(__doc__.rsplit("Usage: ", 1)[1])
    schema = json.loads(pathlib.Path(argv[0]).read_text())
    missing = undescribed(schema)
    if missing:
        print("    FAIL: schema properties without a description; add one to each:")
        for p in sorted(missing):
            print(f"          - {p}")
        sys.exit(1)
    total = sum(1 for _ in walk_properties(schema))
    print(f"    OK: {total} schema properties, each with a description")


if __name__ == "__main__":
    try:
        main(sys.argv[1:])
    except (OSError, json.JSONDecodeError) as e:
        print(f"    FAIL: cannot read the schema: {e}")
        sys.exit(1)
