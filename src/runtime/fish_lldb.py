# lldb's display rules for Fish values, loaded by `fishc debug` with `command script import`.
# fishc's DWARF names the parts of a string, an array and a union as no Fish field can be named,
# `(text)`, `(buffer)` and `(tag)` among them, and these rules recognize a type by those parts
# rather than by its name, which an alias changes.

import json

import lldb

# The most bytes of a string and elements of an array shown.
LONGEST = 1024


def _parts(t):
    return [t.GetFieldAtIndex(i).GetName() for i in range(t.GetNumberOfFields())]


def is_string(t, _dict):
    return _parts(t) == ["(text)"]


def is_array(t, _dict):
    return _parts(t) == ["(buffer)", "(length)", "(capacity)"]


def is_union(t, _dict):
    return _parts(t) == ["(tag)", "(payload)"]


def _part(valobj, name):
    return valobj.GetNonSyntheticValue().GetChildMemberWithName(name)


# A string is one word: a small string's length in bits 1 to 3 and its bytes in the upper seven,
# with the low bit set; otherwise a block holding its length at 8 and a pointer to its bytes at 16.
def string_summary(valobj, _dict):
    word = _part(valobj, "(text)").GetValueAsUnsigned(0)
    if word == 0:
        return None
    if word & 1:
        data = bytes((word >> (8 * (i + 1))) & 0xFF for i in range((word >> 1) & 7))
        cut = False
    else:
        process = valobj.GetProcess()
        error = lldb.SBError()
        length = process.ReadUnsignedFromMemory(word + 8, 8, error)
        if error.Fail():
            return None
        at = process.ReadPointerFromMemory(word + 16, error)
        cut = length > LONGEST
        data = process.ReadMemory(at, min(length, LONGEST), error) if length > 0 else b""
        if error.Fail():
            return None
    return json.dumps(data.decode("utf-8", "replace"), ensure_ascii=False) + ("..." if cut else "")


def _length(valobj):
    return _part(valobj, "(length)").GetValueAsUnsigned(0)


def array_summary(valobj, _dict):
    return "length=%d" % _length(valobj)


class ArrayChildren:
    def __init__(self, valobj, _dict):
        self.valobj = valobj
        self.update()

    def update(self):
        buffer = _part(self.valobj, "(buffer)")
        self.at = buffer.GetValueAsUnsigned(0)
        self.element = buffer.GetType().GetPointeeType()
        self.length = min(_length(self.valobj), LONGEST)
        return False

    def has_children(self):
        return True

    def num_children(self):
        return self.length

    def get_child_index(self, name):
        try:
            return int(name.strip("[]"))
        except ValueError:
            return -1

    def get_child_at_index(self, i):
        if i < 0 or i >= self.length:
            return None
        return self.valobj.CreateValueFromAddress("[%d]" % i, self.at + i * self.element.GetByteSize(), self.element)


# The member a union holds: the payload's part its tag numbers, or what that points to, as a large
# member of a recursive union is kept behind a pointer.
def _held(valobj):
    tag = _part(valobj, "(tag)").GetValueAsUnsigned(0)
    held = _part(valobj, "(payload)").GetChildAtIndex(tag)
    return held.Dereference() if held.GetType().IsPointerType() else held


# The held member's value or summary, or its type's name for one with neither, as `null` is.
def union_summary(valobj, _dict):
    held = _held(valobj)
    if not held.IsValid():
        return None
    return held.GetSummary() or held.GetValue() or held.GetName().lstrip("*")


class UnionChildren:
    def __init__(self, valobj, _dict):
        self.valobj = valobj
        self.update()

    def update(self):
        self.held = _held(self.valobj)
        return False

    def has_children(self):
        return self.num_children() > 0

    # A string's one part is its word, which its summary already shows.
    def num_children(self):
        if not self.held.IsValid() or is_string(self.held.GetType(), None):
            return 0
        return self.held.GetNumChildren()

    def get_child_index(self, name):
        return self.held.GetIndexOfChildWithName(name)

    def get_child_at_index(self, i):
        return self.held.GetChildAtIndex(i)


def __lldb_init_module(debugger, _dict):
    for command in [
        "type summary add -w fish --recognizer-function -F fish_lldb.string_summary fish_lldb.is_string",
        "type summary add -w fish -e --recognizer-function -F fish_lldb.array_summary fish_lldb.is_array",
        "type synthetic add -w fish --recognizer-function -l fish_lldb.ArrayChildren fish_lldb.is_array",
        "type summary add -w fish -e --recognizer-function -F fish_lldb.union_summary fish_lldb.is_union",
        "type synthetic add -w fish --recognizer-function -l fish_lldb.UnionChildren fish_lldb.is_union",
        "type category enable fish",
    ]:
        debugger.HandleCommand(command)
