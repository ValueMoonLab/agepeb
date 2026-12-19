#!/usr/bin/env python3
"""JSON-only claim validator (no PyYAML, stdlib only)."""

import json
import sys


def validate(instance, schema, path="$"):
    errors = []
    valid_types = {"object", "array", "string", "integer", "number", "boolean", "null"}
    allowed = schema.get("type")
    if allowed:
        if isinstance(allowed, str):
            types = [allowed]
        else:
            types = allowed
        for typ in types:
            if typ not in valid_types:
                errors.append("{}: bad schema type {!r}".format(path, typ))
                return errors
        ok = False
        for typ in types:
            if typ == "integer" and isinstance(instance, int) and not isinstance(instance, bool):
                ok = True
            elif typ == "number" and isinstance(instance, (int, float)) and not isinstance(instance, bool):
                ok = True
            elif typ == "string" and isinstance(instance, str):
                ok = True
            elif typ == "boolean" and isinstance(instance, bool):
                ok = True
            elif typ == "null" and instance is None:
                ok = True
            elif typ == "array" and isinstance(instance, list):
                ok = True
            elif typ == "object" and isinstance(instance, dict):
                ok = True
            if ok:
                break
        if not ok:
            errors.append("{}: expected type {}, got {}".format(path, "/".join(types), type(instance).__name__))
            return errors

    if "enum" in schema:
        if instance not in schema["enum"]:
            errors.append("{}: value {!r} not in enum {}".format(path, instance, schema["enum"]))

    if "const" in schema:
        if instance != schema["const"]:
            errors.append("{}: value {!r} does not match const {!r}".format(path, instance, schema["const"]))

    if "minimum" in schema and isinstance(instance, (int, float)) and not isinstance(instance, bool):
        if instance < schema["minimum"]:
            errors.append("{}: {} must be >= {}".format(path, instance, schema["minimum"]))

    if "maximum" in schema and isinstance(instance, (int, float)) and not isinstance(instance, bool):
        if instance > schema["maximum"]:
            errors.append("{}: {} must be <= {}".format(path, instance, schema["maximum"]))

    if isinstance(instance, dict) and isinstance(schema, dict):
        for key in schema.get("required", []):
            if key not in instance:
                errors.append("{}: missing required field {!r}".format(path, key))
        for key, subschema in schema.get("properties", {}).items():
            if key in instance:
                errors.extend(validate(instance[key], subschema, "{}[{}]".format(path, json.dumps(key))))

    if isinstance(instance, list) and "items" in schema:
        for idx, item in enumerate(instance):
            errors.extend(validate(item, schema["items"], "{}[{}]".format(path, idx)))

    return errors


def main(argv):
    if len(argv) != 3:
        sys.stderr.write("usage: validate.py <schema.json> <claim.json>\n")
        return 2
    schema_path, instance_path = argv[1], argv[2]
    try:
        with open(schema_path, "r", encoding="utf-8") as f:
            schema = json.load(f)
    except (OSError, json.JSONDecodeError) as exc:
        sys.stderr.write("schema load failed: {}\n".format(exc))
        return 2
    try:
        with open(instance_path, "r", encoding="utf-8") as f:
            instance = json.load(f)
    except json.JSONDecodeError as exc:
        sys.stderr.write("{}: invalid JSON: {}\n".format(instance_path, exc))
        return 1
    except OSError as exc:
        sys.stderr.write("instance load failed: {}\n".format(exc))
        return 2

    errors = validate(instance, schema)
    if errors:
        for err in errors:
            sys.stderr.write("field error: {}\n".format(err))
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
