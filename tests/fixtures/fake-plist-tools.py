#!/usr/bin/env python3
"""Offline stand-ins for macOS plutil and PlistBuddy, on real XML plist files.

Only the forms the installer and register.sh use are implemented. `plutil
-replace ARRAY.N` follows macOS 26, which inserts a new element at N instead of
replacing it; PlistBuddy `Set :ARRAY:N` replaces it.

Usage: fake-plist-tools.py plutil ARGS... | fake-plist-tools.py PlistBuddy -c CMD FILE
"""
import json
import plistlib
import sys


def load(path):
    with open(path, 'rb') as f:
        return plistlib.load(f)


def save(path, value):
    with open(path, 'wb') as f:
        plistlib.dump(value, f, fmt=plistlib.FMT_XML)


def walk(root, keys):
    node = root
    for key in keys:
        node = node[int(key)] if isinstance(node, list) else node[key]
    return node


def fail(message):
    print(message, file=sys.stderr)
    sys.exit(1)


def plutil(args):
    op = args[0]
    if op in ('-replace', '-insert'):
        keypath, kind, raw, path = args[1:5]
        value = json.loads(raw) if kind == '-json' else raw
        if kind not in ('-json', '-string'):
            fail(f'unsupported plutil type {kind}')
        root = load(path)
        *parents, last = keypath.split('.')
        try:
            parent = walk(root, parents)
        except (KeyError, IndexError, ValueError):
            fail(f'Could not modify plist, error: No value at that key path or invalid key path: {keypath}')
        if isinstance(parent, list):
            # macOS 26: -replace on an array index inserts, like -insert.
            parent.insert(int(last), value)
        elif op == '-insert' and last in parent:
            fail(f'Could not modify plist, error: Value already exists at key path {keypath}')
        else:
            parent[last] = value
        save(path, root)
    elif op == '-extract':
        keypath, fmt, out_flag, out, path = args[1:6]
        if fmt != 'json' or out_flag != '-o' or out != '-':
            fail('unsupported plutil -extract form')
        try:
            value = walk(load(path), keypath.split('.'))
        except (KeyError, IndexError, ValueError):
            fail(f'No value at that key path or invalid key path: {keypath}')
        sys.stdout.write(json.dumps(value, separators=(',', ':')))
    elif op == '-convert':
        fmt, out_flag, out, path = args[1:5]
        if out_flag != '-o':
            fail('unsupported plutil -convert form')
        if fmt == 'json':
            text = json.dumps(load(path), separators=(',', ':'))
            if out == '-':
                sys.stdout.write(text)
            else:
                with open(out, 'w') as f:
                    f.write(text)
        elif fmt == 'xml1':
            with open(path) as f:
                save(out, json.load(f))
        else:
            fail(f'unsupported plutil format {fmt}')
    else:
        fail(f'unsupported plutil operation {op}')


def plistbuddy(args):
    if len(args) != 3 or args[0] != '-c':
        fail('usage: PlistBuddy -c CMD FILE')
    command, path = args[1], args[2]
    verb, _, rest = command.partition(' ')
    entry, _, value = rest.partition(' ')
    keys = entry.lstrip(':').split(':')
    root = load(path)
    try:
        parent = walk(root, keys[:-1])
        if isinstance(parent, list):
            index = int(keys[-1])
            present = 0 <= index < len(parent)
        else:
            index = keys[-1]
            present = index in parent
    except (KeyError, IndexError, ValueError):
        parent, present = None, False
    if verb == 'Print':
        if not present:
            fail(f'Print: Entry, "{entry}", Does Not Exist')
        node = parent[index]
        print(node if isinstance(node, str) else json.dumps(node))
    elif verb == 'Set':
        if not present:
            fail(f'Set: Entry, "{entry}", Does Not Exist')
        parent[index] = value
        save(path, root)
    elif verb == 'Add':
        kind, _, raw = value.partition(' ')
        if parent is None or present:
            fail(f'Add: Entry, "{entry}", Already Exists')
        converted = {'string': lambda: raw, 'integer': lambda: int(raw), 'bool': lambda: raw == 'true'}[kind]()
        if isinstance(parent, list):
            parent.insert(int(keys[-1]), converted)
        else:
            parent[keys[-1]] = converted
        save(path, root)
    else:
        fail(f'unsupported PlistBuddy command {verb}')


if __name__ == '__main__':
    tool, *rest = sys.argv[1:]
    {'plutil': plutil, 'PlistBuddy': plistbuddy}[tool](rest)
