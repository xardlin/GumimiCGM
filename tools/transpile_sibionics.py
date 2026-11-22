#!/usr/bin/env python3
"""
Deterministic Kotlin -> C99 & C# 5 transpiler for JugglucoNG's generated
Sibionics V116A and V115G Clip state machines.

Generates:
  - Sources/CSibionicsEngine/sibionics_v116a.c
  - Sources/CSibionicsEngine/sibionics_v115g_clip.c
  - tools/ParityVerifier/GeneratedV116A.cs
  - tools/ParityVerifier/GeneratedV115GClip.cs
"""

from __future__ import annotations

import pathlib
import re
import sys
from dataclasses import dataclass
from typing import Dict, List, Optional, Tuple

ROOT = pathlib.Path(__file__).resolve().parent.parent
VENDOR_SIB = ROOT / "vendor" / "jugglucong" / "Common" / "src" / "main" / "java" / "tk" / "glucodata" / "drivers" / "sibionics"
V116A_KT = VENDOR_SIB / "v116a" / "SibionicsExactV116A.kt"
V115G_CLIP_KT = VENDOR_SIB / "SibionicsExactV115GClip.kt"

OUT_C_DIR = ROOT / "Sources" / "CSibionicsEngine"
OUT_CS_DIR = ROOT / "tools" / "ParityVerifier"

# ---------------------------------------------------------------------------
# Lexer & Recursive-Descent AST for the subset of Kotlin in generated steps
# ---------------------------------------------------------------------------

TOKEN_SPEC = [
    ("WS", r"\s+"),
    ("HEX", r"0x[0-9a-fA-F]+L?"),
    ("FLOAT", r"\d+\.\d+(?:[eE][+-]?\d+)?[fF]?"),
    ("LONG", r"\d+L"),
    ("INT", r"\d+"),
    ("STR", r'"[^"]*"'),
    ("IDENT", r"[A-Za-z_][A-Za-z0-9_]*"),
    ("OP2", r"<=|>=|==|!=|&&|\|\||->"),
    ("OP1", r"[+\-*/%<>=!.;,(){}\[\]]"),
]
TOKEN_RE = re.compile("|".join(f"(?P<{name}>{pat})" for name, pat in TOKEN_SPEC))


@dataclass
class Tok:
    kind: str
    val: str


def tokenize(src: str) -> List[Tok]:
    out: List[Tok] = []
    pos = 0
    while pos < len(src):
        m = TOKEN_RE.match(src, pos)
        if not m:
            raise ValueError(f"Unexpected char at {pos}: {src[pos:pos+30]!r}")
        pos = m.end()
        kind = m.lastgroup
        if kind == "WS":
            continue
        out.append(Tok(kind, m.group()))
    return out


# AST Nodes
@dataclass
class Node:
    ty: str  # 'int', 'long', 'double', 'bool', 'ptr', 'void', 'unknown'


@dataclass
class Lit(Node):
    kind: str  # 'int', 'long', 'double'
    raw: str


@dataclass
class Var(Node):
    name: str  # e.g. 'DAT_...', 'C_DONE'


@dataclass
class Field(Node):
    obj: Node
    member: str


@dataclass
class Index(Node):
    arr: Node
    idx: Node


@dataclass
class Unary(Node):
    op: str
    expr: Node


@dataclass
class Binary(Node):
    op: str
    left: Node
    right: Node


@dataclass
class Call(Node):
    callee: str  # dotted name or bare name
    args: List[Node]


@dataclass
class MethodCall(Node):
    recv: Node
    method: str
    args: List[Node]


@dataclass
class Assign(Node):
    lhs: Node
    rhs: Node


@dataclass
class IfExpr(Node):
    cond: Node
    then_e: Node
    else_e: Node


@dataclass
class RunBlock(Node):
    stmts: List[Node]
    result: Node


FUNC_RETURN_TYPES: Dict[str, str] = {
    "b": "int",
    "f32": "double",
    "uLt": "bool",
    "uLe": "bool",
    "uGt": "bool",
    "uGe": "bool",
    "u64ToDouble": "double",
    "sBorrow4": "bool",
    "readI32": "int",
    "writeI32": "void",
    "readI64": "long",
    "writeI64": "void",
    "readF32": "double",
    "writeF32": "void",
    "readF64": "double",
    "writeF64": "void",
    "Ptr": "ptr",
    "ByteArray": "ptr",
    "error": "void",
    # Machine/helper functions
    "algorithm_convert_process": "double",
    "Calibration_baseline": "int",
    "adjustment_range": "double",
    "Clipping_filter": "int",
    "Judgment_of_current_abnormality": "int",
    "Abnormal_Judgement": "int",
    "Abnormal_Value_Correction": "double",
    "Kalman_Filter": "double",
    "temperature_compensation": "double",
    "functionFilter": "double",
    "ESA_Compensate": "double",
    "Regular_deconvolution": "double",
    "Arrow_direction": "int",
    "kotlin.math.abs": "double",
    "kotlin.math.exp": "double",
    "Double.fromBits": "double",
}

KT_TO_TY = {
    "Int": "int",
    "Long": "long",
    "Double": "double",
    "Float": "double",
    "Ptr": "ptr",
    "Boolean": "bool",
}


class Parser:
    def __init__(self, tokens: List[Tok], env_types: Dict[str, str]):
        self.toks = tokens
        self.i = 0
        self.env = env_types

    def peek(self, offset: int = 0) -> Optional[Tok]:
        j = self.i + offset
        return self.toks[j] if 0 <= j < len(self.toks) else None

    def consume(self, expected: Optional[str] = None) -> Tok:
        t = self.peek()
        if t is None:
            raise ValueError(f"Unexpected EOF (expected {expected})")
        if expected is not None and t.val != expected:
            raise ValueError(f"Expected {expected!r}, got {t.val!r} at token {self.i}")
        self.i += 1
        return t

    def match(self, val: str) -> bool:
        t = self.peek()
        if t and t.val == val:
            self.i += 1
            return True
        return False

    def parse_stmt(self) -> Node:
        expr = self.parse_expr()
        if self.match("="):
            rhs = self.parse_expr()
            return Assign(ty="void", lhs=expr, rhs=rhs)
        return expr

    def parse_expr(self) -> Node:
        return self.parse_if()

    def parse_if(self) -> Node:
        t = self.peek()
        if t and t.kind == "IDENT" and t.val == "if":
            self.consume("if")
            self.consume("(")
            cond = self.parse_expr()
            self.consume(")")
            then_e = self.parse_expr()
            self.consume("else")
            else_e = self.parse_expr()
            return IfExpr(ty=then_e.ty, cond=cond, then_e=then_e, else_e=else_e)
        return self.parse_or()

    def parse_or(self) -> Node:
        left = self.parse_and()
        while self.match("||"):
            right = self.parse_and()
            left = Binary(ty="bool", op="||", left=left, right=right)
        return left

    def parse_and(self) -> Node:
        left = self.parse_eq()
        while self.match("&&"):
            right = self.parse_eq()
            left = Binary(ty="bool", op="&&", left=left, right=right)
        return left

    def parse_eq(self) -> Node:
        left = self.parse_rel()
        while (t := self.peek()) and t.val in ("==", "!="):
            op = self.consume().val
            right = self.parse_rel()
            left = Binary(ty="bool", op=op, left=left, right=right)
        return left

    def parse_rel(self) -> Node:
        left = self.parse_add()
        while (t := self.peek()) and t.val in ("<", "<=", ">", ">="):
            op = self.consume().val
            right = self.parse_add()
            left = Binary(ty="bool", op=op, left=left, right=right)
        return left

    def parse_add(self) -> Node:
        left = self.parse_mul()
        while (t := self.peek()) and t.val in ("+", "-"):
            op = self.consume().val
            right = self.parse_mul()
            ty = promote_num(left.ty, right.ty)
            left = Binary(ty=ty, op=op, left=left, right=right)
        return left

    def parse_mul(self) -> Node:
        left = self.parse_unary()
        while (t := self.peek()) and t.val in ("*", "/", "%"):
            op = self.consume().val
            right = self.parse_unary()
            ty = promote_num(left.ty, right.ty)
            left = Binary(ty=ty, op=op, left=left, right=right)
        return left

    def parse_unary(self) -> Node:
        t = self.peek()
        if t and t.val in ("-", "!"):
            op = self.consume().val
            inner = self.parse_unary()
            if op == "-" and isinstance(inner, Lit):
                if inner.kind == "long":
                    return Lit(ty="long", kind="long", raw="-" + inner.raw)
                if inner.kind == "int":
                    return Lit(ty="int", kind="int", raw="-" + inner.raw)
                if inner.kind == "double":
                    return Lit(ty="double", kind="double", raw="-" + inner.raw)
            ty = "bool" if op == "!" else inner.ty
            return Unary(ty=ty, op=op, expr=inner)
        return self.parse_postfix()

    def parse_postfix(self) -> Node:
        node = self.parse_primary()
        while (t := self.peek()):
            if t.val == ".":
                self.consume(".")
                name = self.consume().val
                if self.match("("):
                    args: List[Node] = []
                    if not self.match(")"):
                        while True:
                            args.append(self.parse_expr())
                            if self.match(")"):
                                break
                            self.consume(",")
                    # Check if this is a qualified function call like kotlin.math.abs / Double.fromBits
                    if isinstance(node, Var) and node.name in ("Double", "kotlin"):
                        node = Call(ty=FUNC_RETURN_TYPES.get(f"{node.name}.{name}", "double"), callee=f"{node.name}.{name}", args=args)
                    elif isinstance(node, Field) and isinstance(node.obj, Var) and f"{node.obj.name}.{node.member}" == "kotlin.math":
                        full = f"kotlin.math.{name}"
                        node = Call(ty=FUNC_RETURN_TYPES.get(full, "double"), callee=full, args=args)
                    else:
                        ty = infer_method_type(node.ty, name)
                        node = MethodCall(ty=ty, recv=node, method=name, args=args)
                else:
                    if isinstance(node, Var) and node.name in ("kotlin", "Double"):
                        node = Field(ty="unknown", obj=node, member=name)
                    elif isinstance(node, Field) and isinstance(node.obj, Var) and node.obj.name == "kotlin":
                        node = Field(ty="unknown", obj=node, member=name)
                    else:
                        full_member = name
                        mtype = self.env.get(full_member, "unknown")
                        node = Field(ty=mtype, obj=node, member=name)
            elif t.val == "[":
                self.consume("[")
                idx = self.parse_expr()
                self.consume("]")
                node = Index(ty="double", arr=node, idx=idx)
            else:
                break
        return node

    def parse_primary(self) -> Node:
        t = self.peek()
        if t is None:
            raise ValueError("Unexpected EOF in primary")
        if t.val == "(":
            self.consume("(")
            inner = self.parse_expr()
            self.consume(")")
            return inner
        if t.kind == "IDENT" and t.val == "run":
            self.consume("run")
            self.consume("{")
            stmts: List[Node] = []
            while True:
                st = self.parse_stmt()
                if self.match(";"):
                    stmts.append(st)
                    continue
                self.consume("}")
                return RunBlock(ty=st.ty, stmts=stmts, result=st)
        if t.kind == "HEX":
            raw = self.consume().val
            if raw.endswith("L"):
                return Lit(ty="long", kind="long", raw=raw[:-1])
            return Lit(ty="int", kind="int", raw=raw)
        if t.kind == "FLOAT":
            raw = self.consume().val.rstrip("fF")
            return Lit(ty="double", kind="double", raw=raw)
        if t.kind == "LONG":
            raw = self.consume().val[:-1]
            return Lit(ty="long", kind="long", raw=raw)
        if t.kind == "INT":
            raw = self.consume().val
            return Lit(ty="int", kind="int", raw=raw)
        if t.kind == "IDENT":
            name = self.consume().val
            if self.match("("):
                args: List[Node] = []
                if not self.match(")"):
                    while True:
                        args.append(self.parse_expr())
                        if self.match(")"):
                            break
                        self.consume(",")
                return Call(ty=FUNC_RETURN_TYPES.get(name, "unknown"), callee=name, args=args)
            return Var(ty=self.env.get(name, "unknown"), name=name)
        raise ValueError(f"Unexpected token {t} at {self.i}")


def promote_num(a: str, b: str) -> str:
    if a == "double" or b == "double":
        return "double"
    if a == "long" or b == "long":
        return "long"
    return "int"


def infer_method_type(recv_ty: str, method: str) -> str:
    if method == "plus":
        return "ptr"
    if method == "toInt":
        return "int"
    if method == "toLong":
        return "long"
    if method == "toDouble":
        return "double"
    if method == "isNaN":
        return "bool"
    if method in ("and", "or", "xor", "ushr", "inv"):
        return recv_ty if recv_ty in ("int", "long") else "int"
    return "unknown"


# ---------------------------------------------------------------------------
# Code Emitters: C99 and C# 5
# ---------------------------------------------------------------------------

def emit_c99(node: Node, frame_ptr: str = "f") -> str:
    if isinstance(node, Lit):
        if node.kind == "long":
            # Avoid C warning for LLONG_MIN literal; none here, normal LL suffix is fine
            return f"((int64_t){node.raw}LL)"
        if node.kind == "int":
            return f"((int32_t){node.raw})"
        return node.raw
    if isinstance(node, Var):
        if node.name == "C_DONE":
            return "C_DONE"
        return node.name
    if isinstance(node, Field):
        if isinstance(node.obj, Var) and node.obj.name == "f":
            return f"{frame_ptr}->{node.member}"
        return f"{emit_c99(node.obj, frame_ptr)}.{node.member}"
    if isinstance(node, Index):
        return f"{emit_c99(node.arr, frame_ptr)}[{emit_c99(node.idx, frame_ptr)}]"
    if isinstance(node, Unary):
        inner = emit_c99(node.expr, frame_ptr)
        if node.op == "-":
            if node.ty == "int":
                return f"sib_sub32(0, {inner})"
            if node.ty == "long":
                return f"sib_sub64(0, {inner})"
            return f"(-({inner}))"
        return f"(!({inner}))"
    if isinstance(node, Binary):
        l = emit_c99(node.left, frame_ptr)
        r = emit_c99(node.right, frame_ptr)
        if node.op in ("+", "-", "*") and node.ty == "int":
            fn = {"+": "sib_add32", "-": "sib_sub32", "*": "sib_mul32"}[node.op]
            return f"{fn}({l}, {r})"
        if node.op in ("+", "-", "*") and node.ty == "long":
            fn = {"+": "sib_add64", "-": "sib_sub64", "*": "sib_mul64"}[node.op]
            return f"{fn}({l}, {r})"
        return f"(({l}) {node.op} ({r}))"
    if isinstance(node, Assign):
        return f"{emit_c99(node.lhs, frame_ptr)} = {emit_c99(node.rhs, frame_ptr)}"
    if isinstance(node, IfExpr):
        return f"(({emit_c99(node.cond, frame_ptr)}) ? ({emit_c99(node.then_e, frame_ptr)}) : ({emit_c99(node.else_e, frame_ptr)}))"
    if isinstance(node, RunBlock):
        # Flatten nested run blocks in statements as comma-separated void expressions
        parts: List[str] = []
        for s in node.stmts:
            parts.extend(flatten_run_stmt_c99(s, frame_ptr))
        parts.append(f"({emit_c99(node.result, frame_ptr)})")
        return "(" + ", ".join(parts) + ")"
    if isinstance(node, Call):
        args_s = ", ".join(emit_c99(a, frame_ptr) for a in node.args)
        if node.callee == "kotlin.math.abs":
            return f"fabs({args_s})"
        if node.callee == "kotlin.math.exp":
            return f"exp({args_s})"
        if node.callee == "Double.fromBits":
            return f"sib_double_from_bits({args_s})"
        if node.callee == "ByteArray":
            return "sib_empty_ptr()"
        if node.callee == "Ptr":
            if len(node.args) == 1 and isinstance(node.args[0], Call) and node.args[0].callee == "ByteArray":
                return "sib_empty_ptr()"
            if len(node.args) == 2 and isinstance(node.args[0], Call) and node.args[0].callee == "ByteArray":
                return "sib_empty_ptr()"
            return f"sib_ptr({args_s})"
        if node.callee == "error":
            return "C_DONE"
        return f"{node.callee}({args_s})"
    if isinstance(node, MethodCall):
        r = emit_c99(node.recv, frame_ptr)
        m = node.method
        if m == "plus":
            return f"sib_ptr_plus({r}, {emit_c99(node.args[0], frame_ptr)})"
        if m == "toInt":
            if node.recv.ty == "double":
                return f"sib_d2i({r})"
            return f"((int32_t)({r}))"
        if m == "toLong":
            if node.recv.ty == "double":
                return f"sib_d2l({r})"
            return f"((int64_t)({r}))"
        if m == "toDouble":
            return f"((double)({r}))"
        if m == "isNaN":
            return f"isnan({r})"
        if m == "isEmpty":
            if isinstance(node.recv, Field) and node.recv.member == "bytes":
                return f"({emit_c99(node.recv.obj, frame_ptr)}.len == 0)"
            return f"({r}.len == 0)"
        if m == "inv":
            if node.recv.ty == "long":
                return f"(~({r}))"
            return f"((int32_t)(~((uint32_t)({r}))))"
        if m == "ushr":
            amt = emit_c99(node.args[0], frame_ptr)
            if node.recv.ty == "long":
                return f"((int64_t)(((uint64_t)({r})) >> (({amt}) & 63)))"
            return f"((int32_t)(((uint32_t)({r})) >> (({amt}) & 31)))"
        if m in ("and", "or", "xor"):
            op = {"and": "&", "or": "|", "xor": "^"}[m]
            rhs = emit_c99(node.args[0], frame_ptr)
            if node.recv.ty == "long" or node.args[0].ty == "long":
                return f"((int64_t)(((uint64_t)({r})) {op} ((uint64_t)({rhs}))))"
            return f"((int32_t)(((uint32_t)({r})) {op} ((uint32_t)({rhs}))))"
        raise ValueError(f"Unsupported C99 method {m}")
    raise ValueError(f"Unhandled AST node: {node}")


def flatten_run_stmt_c99(node: Node, frame_ptr: str) -> List[str]:
    if isinstance(node, RunBlock):
        out: List[str] = []
        for s in node.stmts:
            out.extend(flatten_run_stmt_c99(s, frame_ptr))
        if isinstance(node.result, Assign):
            out.append(f"(void)({emit_c99(node.result, frame_ptr)})")
        return out
    return [f"(void)({emit_c99(node, frame_ptr)})"]


def emit_cs(node: Node) -> str:
    if isinstance(node, Lit):
        if node.kind == "long":
            return f"((long){node.raw}L)"
        if node.kind == "int":
            return f"((int){node.raw})"
        return node.raw
    if isinstance(node, Var):
        return node.name
    if isinstance(node, Field):
        return f"{emit_cs(node.obj)}.{node.member}"
    if isinstance(node, Index):
        return f"{emit_cs(node.arr)}[{emit_cs(node.idx)}]"
    if isinstance(node, Unary):
        inner = emit_cs(node.expr)
        if node.op == "-":
            return f"(-({inner}))"
        return f"(!({inner}))"
    if isinstance(node, Binary):
        l = emit_cs(node.left)
        r = emit_cs(node.right)
        return f"(({l}) {node.op} ({r}))"
    if isinstance(node, Assign):
        return f"{emit_cs(node.lhs)} = {emit_cs(node.rhs)}"
    if isinstance(node, IfExpr):
        return f"(({emit_cs(node.cond)}) ? ({emit_cs(node.then_e)}) : ({emit_cs(node.else_e)}))"
    if isinstance(node, RunBlock):
        # Emit C# 5 delegate returning int (verified all top-level runs return b(...) == int)
        stmts_cs = flatten_run_stmt_cs(node)
        ret_type = "int"
        if node.ty == "double":
            ret_type = "double"
        elif node.ty == "long":
            ret_type = "long"
        elif node.ty == "bool":
            ret_type = "bool"
        elif node.ty == "ptr":
            ret_type = "Ptr"
        body = " ".join(stmts_cs)
        return f"((Func<{ret_type}>)(delegate() {{ {body} }}))()"
    if isinstance(node, Call):
        args_s = ", ".join(emit_cs(a) for a in node.args)
        if node.callee == "kotlin.math.abs":
            return f"Math.Abs({args_s})"
        if node.callee == "kotlin.math.exp":
            return f"Math.Exp({args_s})"
        if node.callee == "Double.fromBits":
            return f"BitConverter.Int64BitsToDouble({args_s})"
        if node.callee == "ByteArray":
            return "new byte[0]"
        if node.callee == "Ptr":
            if len(node.args) == 1 and isinstance(node.args[0], Call) and node.args[0].callee == "ByteArray":
                return "Ptr.Empty"
            if len(node.args) == 2 and isinstance(node.args[0], Call) and node.args[0].callee == "ByteArray":
                return "Ptr.Empty"
            return f"new Ptr({args_s})"
        return f"{node.callee}({args_s})"
    if isinstance(node, MethodCall):
        r = emit_cs(node.recv)
        m = node.method
        if m == "plus":
            return f"{r}.plus({emit_cs(node.args[0])})"
        if m == "toInt":
            if node.recv.ty == "double":
                return f"d2i({r})"
            return f"((int)({r}))"
        if m == "toLong":
            if node.recv.ty == "double":
                return f"d2l({r})"
            return f"((long)({r}))"
        if m == "toDouble":
            return f"((double)({r}))"
        if m == "isNaN":
            return f"double.IsNaN({r})"
        if m == "isEmpty":
            return f"({r}.Length == 0)"
        if m == "inv":
            return f"(~({r}))"
        if m == "ushr":
            amt = emit_cs(node.args[0])
            if node.recv.ty == "long":
                return f"((long)(((ulong)({r})) >> (int)(({amt}) & 63)))"
            return f"((int)(((uint)({r})) >> (int)(({amt}) & 31)))"
        if m in ("and", "or", "xor"):
            op = {"and": "&", "or": "|", "xor": "^"}[m]
            rhs = emit_cs(node.args[0])
            return f"(({r}) {op} ({rhs}))"
        raise ValueError(f"Unsupported C# method {m}")
    raise ValueError(f"Unhandled AST node: {node}")


def flatten_run_stmt_cs(node: RunBlock) -> List[str]:
    stmts: List[str] = []
    for s in node.stmts:
        if isinstance(s, RunBlock):
            # Inner run { f.x = rhs; dup } inside outer run: only keep assignments
            for sub_s in s.stmts:
                if isinstance(sub_s, Assign):
                    stmts.append(f"{emit_cs(sub_s)};")
            if isinstance(s.result, Assign):
                stmts.append(f"{emit_cs(s.result)};")
        elif isinstance(s, Assign):
            stmts.append(f"{emit_cs(s)};")
        else:
            # Pure expression statement not used
            pass
    stmts.append(f"return {emit_cs(node.result)};")
    return stmts


# ---------------------------------------------------------------------------
# Kotlin Source Section Parser
# ---------------------------------------------------------------------------

def parse_kotlin_generated_sections(kt_text: str) -> Tuple[dict, list, list, list]:
    lines = kt_text.splitlines()
    consts: List[Tuple[str, str, str]] = []  # (kind, name, val) where kind in 'arr', 'double', 'long'
    env_types: Dict[str, str] = {"C_DONE": "int"}

    # Extract constants
    for line in lines:
        m = re.match(r"^private val (ARR_[0-9A-Za-z_]+) = doubleArrayOf\((.+)\)\s*$", line)
        if m:
            consts.append(("arr", m.group(1), m.group(2)))
            env_types[m.group(1)] = "arr"
            continue
        m = re.match(r"^private const val ([A-Za-z0-9_]+): (Double|Long) = (.+)\s*$", line)
        if m:
            ty = m.group(2).lower()
            raw = m.group(3).strip()
            if ty == "long" and raw.endswith("L"):
                raw = raw[:-1]
            consts.append((ty, m.group(1), raw))
            env_types[m.group(1)] = ty
            continue
        m = re.match(r"^private const val (V116_TEMPLATE_HEX) = \"([0-9a-fA-F]+)\"", line)
        if m:
            consts.append(("template_hex", m.group(1), m.group(2)))

    # Parse Frame classes, Step functions, and Dispatcher functions
    frames = []  # list of dicts: name, params=[(n, ty)], fields=[(n, ty, init)]
    steps = []   # list of dicts: name, frame_type, cases=[(pc_int, stmts_ast, ret_ast)]
    wrappers = []  # list of dicts: name, params=[(n, ty)], ret_ty, frame_type, init_args_ast, init_pc, step_prefix, max_chunk

    i = 0
    while i < len(lines):
        line = lines[i]
        m = re.match(r"^private class ([A-Za-z0-9_]+Frame)\((.+)\) \{$", line)
        if m:
            fname = m.group(1)
            params = []
            for part in m.group(2).split(","):
                pm = re.match(r"\s*var ([A-Za-z0-9_]+): (Int|Long|Double|Ptr)", part)
                if not pm:
                    raise ValueError(f"Bad frame param: {part}")
                ty = KT_TO_TY[pm.group(2)]
                params.append((pm.group(1), ty))
                env_types[pm.group(1)] = ty
            fields = []
            i += 1
            while i < len(lines) and not lines[i].startswith("}"):
                fl = lines[i].strip()
                if fl:
                    fm = re.match(r"var ([A-Za-z0-9_]+): (Int|Long|Double|Ptr) = (.+)", fl)
                    if not fm:
                        raise ValueError(f"Bad frame field: {fl}")
                    ty = KT_TO_TY[fm.group(2)]
                    fields.append((fm.group(1), ty, fm.group(3)))
                    env_types[fm.group(1)] = ty
                i += 1
            frames.append({"name": fname, "params": params, "fields": fields})
            i += 1
            continue

        m = re.match(r"^private fun ([A-Za-z0-9_]+Step\d+)\(f: ([A-Za-z0-9_]+Frame), pc: Int\): Int \{$", line)
        if m:
            sname, ftype = m.group(1), m.group(2)
            i += 1
            assert lines[i].strip() == "return when (pc) {", f"Unexpected start of step {sname}: {lines[i]}"
            i += 1
            cases = []
            while i < len(lines):
                cl = lines[i].strip()
                if cl.startswith("else ->"):
                    # skip else -> error(...)
                    while i < len(lines) and lines[i].strip() != "}":
                        i += 1
                    break
                cm = re.match(r"^(\d+) -> \{$", cl)
                if cm:
                    pc_val = int(cm.group(1))
                    i += 1
                    body_lines: List[str] = []
                    while i < len(lines) and lines[i].strip() != "}":
                        sl = lines[i].strip()
                        if sl:
                            body_lines.append(sl)
                        i += 1
                    if not body_lines:
                        raise ValueError(f"Empty case {pc_val} in {sname}")
                    stmt_asts = [Parser(tokenize(s), env_types).parse_stmt() for s in body_lines[:-1]]
                    ret_ast = Parser(tokenize(body_lines[-1]), env_types).parse_expr()
                    cases.append((pc_val, stmt_asts, ret_ast))
                i += 1
            steps.append({"name": sname, "frame_type": ftype, "cases": cases})
            i += 1
            continue

        m = re.match(r"^private fun (algorithm_convert_process|Calibration_baseline|adjustment_range|Clipping_filter)\((.+)\): (Int|Double) \{$", line)
        if m:
            wname = m.group(1)
            ret_ty = KT_TO_TY[m.group(3)]
            params = []
            for part in m.group(2).split(","):
                pm = re.match(r"\s*([A-Za-z0-9_]+): (Int|Long|Double|Ptr)", part)
                if not pm:
                    raise ValueError(f"Bad wrapper param: {part}")
                ty = KT_TO_TY[pm.group(2)]
                params.append((pm.group(1), ty))
                env_types[pm.group(1)] = ty
            i += 1
            frame_line = lines[i].strip()
            fm = re.match(r"val f = ([A-Za-z0-9_]+Frame)\((.+)\)$", frame_line)
            assert fm, f"Bad frame init in {wname}: {frame_line}"
            ftype = fm.group(1)
            init_args = [Parser(tokenize(a), env_types).parse_expr() for a in fm.group(2).split(",")]
            i += 1
            pm = re.match(r"var pc = (\d+)", lines[i].strip())
            assert pm, f"Bad pc init in {wname}: {lines[i]}"
            init_pc = int(pm.group(1))
            step_prefix = ""
            max_chunk = -1
            while i < len(lines) and not lines[i].startswith("}"):
                sm = re.match(r"\s*(\d+) -> ([A-Za-z0-9_]+Step)\d+\(f, pc\)", lines[i])
                if sm:
                    max_chunk = max(max_chunk, int(sm.group(1)))
                    step_prefix = sm.group(2)
                i += 1
            wrappers.append({
                "name": wname,
                "params": params,
                "ret_ty": ret_ty,
                "frame_type": ftype,
                "init_args": init_args,
                "init_pc": init_pc,
                "step_prefix": step_prefix,
                "max_chunk": max_chunk,
            })
            i += 1
            continue

        i += 1

    return {"consts": consts, "env_types": env_types}, frames, steps, wrappers


C_TYPE_MAP = {"int": "int32_t", "long": "int64_t", "double": "double", "ptr": "SibPtr", "bool": "bool"}
CS_TYPE_MAP = {"int": "int", "long": "long", "double": "double", "ptr": "Ptr", "bool": "bool"}


def c99_runtime_preamble(prefix_tag: str) -> str:
    return f"""
#include "CSibionicsEngine.h"
#include <math.h>
#include <string.h>

#define C_DONE (-1)

typedef struct {{
    uint8_t *base;
    int32_t off;
    int32_t len;
}} SibPtr;

static inline SibPtr sib_empty_ptr(void) {{
    SibPtr p = {{ NULL, 0, 0 }};
    return p;
}}

static inline SibPtr sib_ptr(uint8_t *base, int32_t len) {{
    SibPtr p = {{ base, 0, len }};
    return p;
}}

static inline SibPtr sib_ptr_plus(SibPtr p, int32_t delta) {{
    SibPtr out = {{ p.base, p.off + delta, p.len }};
    return out;
}}

static inline int32_t sib_add32(int32_t a, int32_t b) {{
    return (int32_t)((uint32_t)a + (uint32_t)b);
}}

static inline int32_t sib_sub32(int32_t a, int32_t b) {{
    return (int32_t)((uint32_t)a - (uint32_t)b);
}}

static inline int32_t sib_mul32(int32_t a, int32_t b) {{
    return (int32_t)((uint32_t)a * (uint32_t)b);
}}

static inline int64_t sib_add64(int64_t a, int64_t b) {{
    return (int64_t)((uint64_t)a + (uint64_t)b);
}}

static inline int64_t sib_sub64(int64_t a, int64_t b) {{
    return (int64_t)((uint64_t)a - (uint64_t)b);
}}

static inline int64_t sib_mul64(int64_t a, int64_t b) {{
    return (int64_t)((uint64_t)a * (uint64_t)b);
}}

static inline int32_t sib_d2i(double x) {{
    if (isnan(x)) return 0;
    if (x >= 2147483647.0) return 2147483647;
    if (x <= -2147483648.0) return (-2147483647 - 1);
    return (int32_t)x;
}}

static inline int64_t sib_d2l(double x) {{
    if (isnan(x)) return 0;
    if (x >= 9223372036854775807.0) return 9223372036854775807LL;
    if (x <= -9223372036854775808.0) return (-9223372036854775807LL - 1LL);
    return (int64_t)x;
}}

static inline int b(int cond) {{
    return cond ? 1 : 0;
}}

static inline double f32(double value) {{
    return (double)((float)value);
}}

static inline bool uLt(int32_t a, int32_t c) {{
    return (uint32_t)a < (uint32_t)c;
}}

static inline bool uLe(int32_t a, int32_t c) {{
    return (uint32_t)a <= (uint32_t)c;
}}

static inline bool uGt(int32_t a, int32_t c) {{
    return (uint32_t)a > (uint32_t)c;
}}

static inline bool uGe(int32_t a, int32_t c) {{
    return (uint32_t)a >= (uint32_t)c;
}}

static inline double u64ToDouble(int64_t value) {{
    return (double)((uint64_t)value);
}}

static inline bool sBorrow4(int32_t a, int32_t c) {{
    int32_t r = sib_sub32(a, c);
    return (((a ^ c) & (a ^ r)) < 0);
}}

static inline int32_t readI32(SibPtr p) {{
    const uint8_t *q = p.base + p.off;
    uint32_t v = ((uint32_t)q[0]) | (((uint32_t)q[1]) << 8) |
                 (((uint32_t)q[2]) << 16) | (((uint32_t)q[3]) << 24);
    return (int32_t)v;
}}

static inline void writeI32(SibPtr p, int32_t value) {{
    uint8_t *q = p.base + p.off;
    uint32_t v = (uint32_t)value;
    q[0] = (uint8_t)(v & 0xffu);
    q[1] = (uint8_t)((v >> 8) & 0xffu);
    q[2] = (uint8_t)((v >> 16) & 0xffu);
    q[3] = (uint8_t)((v >> 24) & 0xffu);
}}

static inline int64_t readI64(SibPtr p) {{
    const uint8_t *q = p.base + p.off;
    uint64_t v = 0;
    for (int i = 0; i < 8; i++) {{
        v |= ((uint64_t)q[i]) << (8 * i);
    }}
    return (int64_t)v;
}}

static inline void writeI64(SibPtr p, int64_t value) {{
    uint8_t *q = p.base + p.off;
    uint64_t v = (uint64_t)value;
    for (int i = 0; i < 8; i++) {{
        q[i] = (uint8_t)((v >> (8 * i)) & 0xffu);
    }}
}}

static inline double readF32(SibPtr p) {{
    int32_t bits = readI32(p);
    float f;
    memcpy(&f, &bits, 4);
    return (double)f;
}}

static inline void writeF32(SibPtr p, double value) {{
    float f = (float)value;
    int32_t bits;
    memcpy(&bits, &f, 4);
    writeI32(p, bits);
}}

static inline double readF64(SibPtr p) {{
    int64_t bits = readI64(p);
    double d;
    memcpy(&d, &bits, 8);
    return d;
}}

static inline void writeF64(SibPtr p, double value) {{
    int64_t bits;
    memcpy(&bits, &value, 8);
    writeI64(p, bits);
}}

static inline double sib_double_from_bits(int64_t bits) {{
    double d;
    memcpy(&d, &bits, 8);
    return d;
}}

static inline float rf(SibPtr p, int32_t offset) {{
    return (float)readF32(sib_ptr_plus(p, offset));
}}

static inline void wf(SibPtr p, int32_t offset, float value) {{
    writeF32(sib_ptr_plus(p, offset), (double)value);
}}

static inline int32_t ri(SibPtr p, int32_t offset) {{
    return readI32(sib_ptr_plus(p, offset));
}}

static inline void wi(SibPtr p, int32_t offset, int32_t value) {{
    writeI32(sib_ptr_plus(p, offset), value);
}}
"""


V116A_C99_HELPERS = """
static int32_t Judgment_of_current_abnormality(SibPtr p, double rawValue, double temperature, int32_t index) {
    if (p.len == 0) return 0;
    float raw = (float)rawValue;
    float temp = (float)temperature;
    int32_t flag = (raw > 70.0f && index < 60) ? 1 : 0;
    float previous = rf(p, 0x0c);
    float mean = (previous + raw) * 0.5f;
    float a = previous - mean;
    float b_val = raw - mean;
    float variance = (a * a + b_val * b_val) * 0.5f;
    wi(p, 0x04, flag);
    wf(p, 0x08, previous);
    wf(p, 0x0c, raw);
    wf(p, 0x10, variance);
    if (
        (fabsf(rf(p, 0) - raw) > 3.5f && variance > 1.0f && index > 20 && flag == 0) ||
        (raw < 1.0f && index < 60) ||
        ((double)raw <= 0.11 && index < 2880) ||
        (temp < 29.0f && (double)raw <= 0.3 && index < 2880) ||
        (raw < 1.0f && index > 2879) ||
        (ri(p, 0x18) == 1 && rf(p, 0x1c) > 0.0f && index > 20 && rf(p, 0x1c) < raw)
    ) {
        flag = 1;
        wi(p, 0x04, 1);
    }
    if (
        (rf(p, 0x1c) < raw && index > 20 && flag == 0) ||
        (index < 21 && raw < 10.0f && rf(p, 0x1c) < raw)
    ) {
        wf(p, 0x1c, raw);
    }
    wf(p, 0, raw);
    wi(p, 0x18, flag);
    return flag;
}

static int32_t Abnormal_Judgement(SibPtr p, double rawValue, double temperature, int32_t index) {
    if (p.len == 0) return 0;
    for (int32_t offset = 0; offset <= 0x34; offset += 4) {
        writeI32(sib_ptr_plus(p, offset), readI32(sib_ptr_plus(p, offset + 4)));
    }
    int32_t current = Judgment_of_current_abnormality(sib_ptr_plus(p, 0x44), rawValue, temperature, index);
    wf(p, 0x38, (float)current);
    wf(p, 0x3c, 0.0f);
    float abnormalCount = 0.0f;
    if (index > 14) {
        for (int32_t offset = 0; offset <= 0x34; offset += 4) {
            if (rf(p, offset) == 1.0f) abnormalCount += 1.0f;
        }
        if (current == 1) abnormalCount += 1.0f;
        wf(p, 0x3c, abnormalCount);
    }
    int32_t zeroStreak = ((float)rawValue == 0.0f) ? (ri(p, 0x40) + 1) : 0;
    wi(p, 0x40, zeroStreak);
    int32_t result = ((float)temperature < 10.0f) ? 1 : (((float)temperature > 42.0f) ? 2 : 0);
    if (zeroStreak >= 2) return result | 0x10;
    if (abnormalCount >= 7.0f) result |= 0x20;
    return result;
}

static double Abnormal_Value_Correction(SibPtr p, double sensitivity, double rawValue, int32_t index) {
    (void)sensitivity;
    if (p.len == 0) return 0.0;
    float raw = (float)rawValue;
    float old[19];
    for (int i = 0; i < 19; i++) old[i] = rf(p, 0x10 + i * 4);
    for (int i = 0; i < 19; i++) wf(p, 0x0c + i * 4, old[i]);
    float result = raw;
    if (index > 20) {
        float previous = rf(p, 0x08);
        float delta = raw - previous;
        if (delta >= 1.0f && delta < 2.0f) {
            result = (previous + raw) * 0.5f;
        } else if (delta <= -1.0f) {
            float average = old[0] + 0.0f;
            for (int i = 1; i < 19; i++) average += old[i];
            average = (average + raw) / 20.0f;
            if (average > previous) {
                result = previous - 0.5f;
            } else if (average - raw < 3.0f && fabsf(raw - rf(p, 0x04)) < 0.5f) {
                result = (average + raw) * 0.5f;
            } else {
                result = average;
            }
        } else if (delta >= 2.0f) {
            if (delta > 8.0f && raw >= 35.0f) {
                result = raw;
            } else {
                float average = old[0] + 0.0f;
                for (int i = 1; i < 19; i++) average += old[i];
                average = (average + raw) / 20.0f;
                result = (average < previous) ? (previous + 0.3f) : average;
            }
        }
    }
    wf(p, 0x58, raw);
    wf(p, 0x04, raw);
    wf(p, 0x08, result);
    return (double)result;
}

static double Kalman_Filter(SibPtr p, double measurementValue, int32_t index) {
    if (p.len == 0) return 0.0;
    float measurement = (float)measurementValue;
    if (index <= 1) {
        wf(p, 0, measurement);
        return (double)measurement;
    }
    float state = rf(p, 0);
    float pMinus = rf(p, 0x18) + rf(p, 0x14);
    float gain = pMinus / (pMinus + rf(p, 0x10));
    wf(p, 0x08, pMinus);
    wf(p, 0x0c, gain);
    float next = gain * (measurement - state) + state;
    wf(p, 0x04, state);
    wf(p, 0, next);
    wf(p, 0x18, pMinus * (1.0f - gain));
    return (double)next;
}

static double temperature_compensation(SibPtr p, double temperatureValue, double inputValue, int32_t index) {
    float temperature = (float)temperatureValue;
    float input = (float)inputValue;
    float buffer[10];
    for (int i = 0; i < 10; i++) buffer[i] = rf(p, i * 4);
    float lastAverage = rf(p, 0x28);
    for (int i = 0; i < 9; i++) wf(p, i * 4, buffer[i + 1]);

    float selectedTemperature;
    if (temperature >= 42.0f) {
        selectedTemperature = (isfinite(lastAverage) && lastAverage >= 10.0f && lastAverage <= 42.0f) ? lastAverage : 32.5f;
    } else if (fabsf(lastAverage - rf(p, 0x2c)) <= 5.0f) {
        selectedTemperature = (temperature > 10.0f) ? temperature : 10.0f;
    } else {
        selectedTemperature = 31.5f;
    }
    wf(p, 0x24, selectedTemperature);
    wf(p, 0x28, rf(p, 0x2c));

    float average;
    if (index < 9) {
        average = (!isfinite(temperature) || temperature < 10.0f || temperature > 42.0f) ? 32.5f : temperature;
    } else {
        float total = buffer[1] + 0.0f;
        for (int i = 2; i <= 9; i++) total += buffer[i];
        average = (total + selectedTemperature) / 10.0f;
    }
    float runningSum = average + rf(p, 0x34);
    wf(p, 0x34, runningSum);
    wf(p, 0x2c, average);
    wf(p, 0x30, runningSum / (float)(index + 1));

    double x = (double)average;
    float polynomial = (float)(
        pow(x, 5.0) * 0.00002677628435776569 +
        pow(x, 3.0) * 0.061271119862794876 +
        (double)(average * -0.03786363f) +
        x * x * -0.7637396454811096 +
        pow(x, 4.0) * -0.0019132299348711967 +
        pow(x, 6.0) * -0.00000013804908860493015 +
        65.21018525
    );
    return (double)((float)(((double)input - 0.5) * (34.2 - (double)polynomial) * 0.04 + (double)input));
}

static double functionFilter(double inputValue, SibPtr y, SibPtr x, SibPtr a, SibPtr b_ptr, int32_t index) {
    float input = (float)inputValue;
    if (index == 0) {
        float output = rf(b_ptr, 0) * input;
        wf(y, 0, output);
        wf(x, 0, input);
        return (double)output;
    }
    if (index == 1) {
        float output = (rf(b_ptr, 0) * input + rf(b_ptr, 4) * rf(x, 0)) - rf(a, 4) * rf(y, 0);
        wf(y, 4, output);
        wf(x, 4, input);
        return (double)output;
    }
    float output = ((rf(b_ptr, 0) * input + rf(b_ptr, 4) * rf(x, 4) + rf(b_ptr, 8) * rf(x, 0)) -
        rf(a, 4) * rf(y, 4)) - rf(a, 8) * rf(y, 0);
    float previousX = rf(x, 4);
    wf(y, 8, output);
    wf(x, 4, input);
    wf(x, 0, previousX);
    wf(y, 0, rf(y, 4));
    wf(y, 4, output);
    return (double)output;
}

static double ESA_Compensate(SibPtr p, double currentValue, double compensationValue, int32_t index) {
    (void)index;
    float current = (float)currentValue;
    float compensation = (float)compensationValue;
    float a = rf(p, 4);
    float b_v = rf(p, 8);
    float c = rf(p, 0x0c);
    float d = rf(p, 0x10);
    wf(p, 0, a);
    wf(p, 4, b_v);
    wf(p, 8, c);
    wf(p, 0x0c, d);
    wf(p, 0x10, compensation);
    return (double)((a + 0.0f + b_v + c + d + compensation) / 5.0f + current);
}

static const double V116_DECONVOLUTION[30] = {
    0.212986954, -0.0156069197, -0.0116342456, -0.00867279838, -0.00646517451,
    -0.00481949149, -0.00359270964, -0.00267819938, -0.00199647318, -0.0014882767,
    -0.00110943843, -0.00082703048, -0.000616506464, -0.000459568035, -0.000342574398,
    -0.000255356686, -0.000190334098, -0.000141854993, -0.000105705658, -0.0000787440606,
    -0.0000586267495, -0.0000436051657, -0.0000323736611, -0.0000239560144, -0.0000176205797,
    -0.0000128166926, -0.00000912680852, -0.00000623020949, -0.0000038751286, -0.00000185686662
};

static double Regular_deconvolution(SibPtr p, double inputValue, int32_t index) {
    (void)index;
    float input = (float)inputValue;
    for (int32_t offset = 0x08; offset < 0xf0; offset += 8) {
        writeI64(sib_ptr_plus(p, offset), readI64(sib_ptr_plus(p, offset + 8)));
    }
    writeF64(sib_ptr_plus(p, 0xf0), (double)input);
    float sum = 0.0f;
    int32_t offset = 0xf0;
    for (int i = 0; i < 30; i++) {
        sum = (float)((double)sum + readF64(sib_ptr_plus(p, offset)) * V116_DECONVOLUTION[i]);
        offset -= 8;
    }
    if (input < 3.5f) return (double)input;
    return (double)((float)((double)sum * ((input > 15.0f) ? 6.65 : 6.7)));
}

static int32_t Arrow_direction(SibPtr p, double inputValue, int32_t index) {
    if (p.len == 0) return 0;
    float rounded = (float)(sib_d2i((double)((float)inputValue * 10.0f + 0.5f)) / 10.0f);
    float previousValue = rf(p, 0x0c);
    float delta = rounded - previousValue;
    double absolute = fabs((double)delta);
    wf(p, 0x08, rounded);
    int32_t direction;
    if (absolute >= 0.3) {
        if (absolute < 0.55) {
            direction = (delta >= 0.0f) ? 1 : -1;
        } else if (delta >= 0.0f) {
            int32_t previous = ri(p, 4);
            direction = uLt(sib_sub32(previous, 1), 2) ? 2 : 1;
        } else {
            int32_t previous = ri(p, 4);
            direction = uLt(previous, -2) ? -1 : -2;
        }
    } else if (rounded < 4.5f && absolute >= 0.1) {
        direction = (delta >= 0.0f) ? 1 : -1;
    } else {
        direction = 0;
    }
    wi(p, 0, direction);
    int32_t downCount = (delta < -0.1f) ? sib_add32(ri(p, 0x18), 1) : 0;
    wi(p, 0x18, downCount);
    int32_t upCount = (delta > 0.1f) ? sib_add32(ri(p, 0x14), 1) : 0;
    wi(p, 0x14, upCount);
    int32_t steadyCount = (direction == 0) ? sib_add32(ri(p, 0x1c), 1) : 0;
    wi(p, 0x1c, steadyCount);
    if (upCount >= 2 && direction == 0) {
        direction = 1;
        wi(p, 0, 1);
    }
    if (downCount >= 2 && direction == 0) {
        direction = -1;
        wi(p, 0, -1);
    }
    int32_t previousDirection = ri(p, 4);
    int32_t stable = ri(p, 0x20);
    if (steadyCount >= 2) {
        if (previousDirection < -1) direction = -1;
        else if (previousDirection > 1) direction = 1;
        wi(p, 0, direction);
    }
    if (previousDirection == direction) {
        stable += 1;
    } else if (stable < 3) {
        stable = 0;
        previousDirection = direction;
    } else {
        direction = previousDirection;
        wi(p, 0, direction);
        stable = 0;
    }
    wi(p, 0x20, stable);
    if (index == 0) {
        direction = 5;
        wi(p, 0, 5);
    }
    wi(p, 4, direction);
    wf(p, 0x0c, rounded);
    wf(p, 0x10, previousValue);
    return direction;
}

static float changeV116Sensitivity(float decodedValue) {
    double decoded = (double)decodedValue;
    if (decoded < 0.85) return 1.35f;
    if (decodedValue > 2.5f) return 1.45f;
    if (decoded < 0.9) return 0.93f;
    if (decodedValue < 1.0f) return 1.02f;
    if (decoded < 1.1) return 1.12f;
    if (decoded < 1.2) return 1.22f;
    double mult;
    if (decoded < 1.3) mult = 0.95;
    else if (decoded < 1.4) mult = 0.93;
    else if (decoded < 1.5) mult = 0.92;
    else if (decoded < 1.6) mult = 0.92;
    else if (decoded < 1.7) mult = 0.92;
    else if (decoded < 1.8) mult = 0.91;
    else if (decoded < 1.9) mult = 0.9;
    else mult = 0.89;
    return (float)(decoded * mult);
}
"""


V116A_C99_API = """
#define V116A_SNAPSHOT_MAGIC 0x53313136
#define V116A_SNAPSHOT_VERSION 2
#define V116A_CONTEXT_ONLY_VERSION 1
#define V116A_HEADER_SIZE 12
#define V116A_HELD_STATE_SIZE 16
#define V116A_ESA_BUFFER_OFFSET 0x538
#define V116A_ESA_BUFFER_SLOTS 5
#define V116A_DECONV_INPUT_OFFSET (0x858 + 0xf0)

static float v116a_temp_compensated_value(float input, float averageTemperature) {
    if (!isfinite(input) || !isfinite(averageTemperature)) return NAN;
    double x = (double)averageTemperature;
    double poly =
        x * -0.03786363 +
        x * x * -0.7637396454811096 +
        pow(x, 3.0) * 0.061271119862794876 +
        pow(x, 4.0) * -0.0019132299348711967 +
        pow(x, 5.0) * 0.00002677628435776569 +
        pow(x, 6.0) * -0.00000013804908860493015 +
        65.21018525;
    return (float)(((double)input - 0.5) * (34.2 - poly) * 0.04 + (double)input);
}

static void v116a_new_context(uint8_t *dst, float decodedSensitivity) {
    memset(dst, 0, SIB_V116A_CONTEXT_ALLOC);
    memcpy(dst, V116_TEMPLATE_BYTES, SIB_V116A_CONTEXT_SIZE);
    writeF32(sib_ptr_plus(sib_ptr(dst, SIB_V116A_CONTEXT_SIZE), 0xdc), (double)changeV116Sensitivity(decodedSensitivity));
}

void sib_v116a_init(SibionicsV116AState *st, float decoded_sensitivity) {
    st->decoded_sensitivity = isfinite(decoded_sensitivity) ? decoded_sensitivity : 1.27f;
    sib_v116a_reset(st);
}

void sib_v116a_configure(SibionicsV116AState *st, float decoded_sensitivity) {
    float norm = isfinite(decoded_sensitivity) ? decoded_sensitivity : 1.27f;
    uint32_t a, b_bits;
    memcpy(&a, &norm, 4);
    memcpy(&b_bits, &st->decoded_sensitivity, 4);
    if (a == b_bits) return;
    st->decoded_sensitivity = norm;
    sib_v116a_reset(st);
}

void sib_v116a_reset(SibionicsV116AState *st) {
    v116a_new_context(st->context, st->decoded_sensitivity);
    st->held_calibration_offset_mmol = 0.0f;
    st->last_stage_esa_bits = 0;
    st->has_stage_state = false;
    st->has_observation = false;
    memset(&st->latest_observation, 0, sizeof(st->latest_observation));
    st->has_chemical_signal = false;
    st->latest_chemical_mmol = 0.0f;
    st->latest_quality_flags = 0;
}

bool sib_v116a_process(SibionicsV116AState *st, float raw_mmol, float temp_c, int32_t index, float *out_display_mmol) {
    if (!isfinite(raw_mmol) || raw_mmol <= 0.0f || !isfinite(temp_c) || index < 1) {
        st->has_chemical_signal = false;
        st->has_observation = false;
        return false;
    }
    uint8_t trend_buf[4] = {0};
    SibPtr trend_ptr = sib_ptr(trend_buf, 4);
    SibPtr ctx_ptr = sib_ptr(st->context, SIB_V116A_CONTEXT_SIZE);
    float output = (float)algorithm_convert_process(
        ctx_ptr, (double)raw_mmol, (double)temp_c, 0.0,
        index, trend_ptr, 4.4, 11.1
    );
    float filtered = (float)readF32(sib_ptr_plus(ctx_ptr, 0x158));
    float avgTemp = (float)readF32(sib_ptr_plus(ctx_ptr, 0x9a0));
    float compensated = v116a_temp_compensated_value(filtered, avgTemp);
    float activeSens = (float)readF32(sib_ptr_plus(ctx_ptr, 0xdc));
    int32_t qFlags = readI32(sib_ptr_plus(ctx_ptr, 0x34));
    float chemical = (isfinite(activeSens) && activeSens > 0.0f)
        ? fmaxf(compensated / activeSens, 0.0f)
        : NAN;
    st->has_chemical_signal = true;
    st->latest_chemical_mmol = chemical;
    st->latest_quality_flags = qFlags;

    double stageEsa = readF64(sib_ptr_plus(ctx_ptr, V116A_DECONV_INPUT_OFFSET));
    int64_t stageEsaBits;
    memcpy(&stageEsaBits, &stageEsa, 8);
    float stageCalibrated = (float)stageEsa;
    if (stageEsaBits != st->last_stage_esa_bits &&
        isfinite(stageCalibrated) && stageCalibrated > 0.0f && isfinite(chemical)) {
        st->last_stage_esa_bits = stageEsaBits;
        st->held_calibration_offset_mmol = stageCalibrated - chemical;
        st->has_stage_state = true;
    }
    st->has_observation = false;
    if (st->has_stage_state && isfinite(chemical) && isfinite(activeSens) && activeSens > 0.0f) {
        float calibrated = chemical + st->held_calibration_offset_mmol;
        if (isfinite(calibrated) && calibrated > 0.0f) {
            float compSum = 0.0f;
            for (int slot = 0; slot < V116A_ESA_BUFFER_SLOTS; slot++) {
                compSum += (float)readF32(sib_ptr_plus(ctx_ptr, V116A_ESA_BUFFER_OFFSET + slot * 4));
            }
            st->has_observation = true;
            st->latest_observation.calibrated_mmol = calibrated;
            st->latest_observation.chemical_mmol = chemical;
            st->latest_observation.sensor_state_compensation_mmol = compSum / (float)V116A_ESA_BUFFER_SLOTS;
            st->latest_observation.quality_flags = qFlags;
            st->latest_observation.factory_sensitivity = changeV116Sensitivity(st->decoded_sensitivity);
            st->latest_observation.active_sensitivity = activeSens;
            st->latest_observation.sensor_age_minutes = index;
            st->latest_observation.family = 116;
        }
    }

    if (isfinite(output) && output > 0.0f) {
        if (out_display_mmol) *out_display_mmol = output;
        return true;
    }
    return false;
}

uint64_t sib_v116a_state_hash(const SibionicsV116AState *st) {
    uint64_t hash = 1469598103934665603ULL;
    for (size_t i = 0; i < SIB_V116A_CONTEXT_SIZE; i++) {
        hash ^= (uint64_t)st->context[i];
        hash *= 1099511628211ULL;
    }
    return hash;
}

size_t sib_v116a_snapshot(const SibionicsV116AState *st, uint8_t *out_buf, size_t max_len) {
    if (!out_buf || max_len < SIB_V116A_SNAPSHOT_SIZE) return 0;
    SibPtr hdr = sib_ptr(out_buf, (int32_t)SIB_V116A_SNAPSHOT_SIZE);
    writeI32(hdr, V116A_SNAPSHOT_MAGIC);
    writeI32(sib_ptr_plus(hdr, 4), V116A_SNAPSHOT_VERSION);
    int32_t sens_bits;
    memcpy(&sens_bits, &st->decoded_sensitivity, 4);
    writeI32(sib_ptr_plus(hdr, 8), sens_bits);
    memcpy(out_buf + V116A_HEADER_SIZE, st->context, SIB_V116A_CONTEXT_SIZE);
    SibPtr held = sib_ptr_plus(hdr, V116A_HEADER_SIZE + SIB_V116A_CONTEXT_SIZE);
    writeF32(held, (double)st->held_calibration_offset_mmol);
    writeI64(sib_ptr_plus(held, 4), st->last_stage_esa_bits);
    writeI32(sib_ptr_plus(held, 12), st->has_stage_state ? 1 : 0);
    return SIB_V116A_SNAPSHOT_SIZE;
}

bool sib_v116a_restore(SibionicsV116AState *st, float decoded_sensitivity, const uint8_t *buf, size_t len) {
    if (!buf || len < V116A_HEADER_SIZE) return false;
    SibPtr hdr = sib_ptr((uint8_t *)(uintptr_t)buf, (int32_t)len);
    if (readI32(hdr) != V116A_SNAPSHOT_MAGIC) return false;
    int32_t version = readI32(sib_ptr_plus(hdr, 4));
    size_t expected = 0;
    if (version == V116A_SNAPSHOT_VERSION) expected = V116A_HEADER_SIZE + SIB_V116A_CONTEXT_SIZE + V116A_HELD_STATE_SIZE;
    else if (version == V116A_CONTEXT_ONLY_VERSION) expected = V116A_HEADER_SIZE + SIB_V116A_CONTEXT_SIZE;
    else return false;
    if (len != expected) return false;
    int32_t sens_bits;
    memcpy(&sens_bits, &decoded_sensitivity, 4);
    if (readI32(sib_ptr_plus(hdr, 8)) != sens_bits) return false;
    st->decoded_sensitivity = decoded_sensitivity;
    memset(st->context, 0, SIB_V116A_CONTEXT_ALLOC);
    memcpy(st->context, buf + V116A_HEADER_SIZE, SIB_V116A_CONTEXT_SIZE);
    if (version == V116A_SNAPSHOT_VERSION) {
        SibPtr held = sib_ptr_plus(hdr, V116A_HEADER_SIZE + SIB_V116A_CONTEXT_SIZE);
        st->held_calibration_offset_mmol = (float)readF32(held);
        st->last_stage_esa_bits = readI64(sib_ptr_plus(held, 4));
        st->has_stage_state = (readI32(sib_ptr_plus(held, 12)) != 0);
    } else {
        st->held_calibration_offset_mmol = 0.0f;
        double esa = readF64(sib_ptr_plus(sib_ptr(st->context, SIB_V116A_CONTEXT_SIZE), V116A_DECONV_INPUT_OFFSET));
        memcpy(&st->last_stage_esa_bits, &esa, 8);
        st->has_stage_state = false;
    }
    st->has_chemical_signal = false;
    st->has_observation = false;
    return true;
}
"""


def generate_c99_file(meta: dict, frames: list, steps: list, wrappers: list, is_v116: bool) -> str:
    lines: List[str] = []
    lines.append("/* AUTO-GENERATED by tools/transpile_sibionics.py from ctqvva/JugglucoNG (GPL-3.0). Do not edit manually. */")
    lines.append(c99_runtime_preamble("v116" if is_v116 else "v115"))

    # Constants
    for kind, name, val in meta["consts"]:
        if kind == "arr":
            lines.append(f"static const double {name}[] = {{ {val} }};")
        elif kind == "double":
            lines.append(f"static const double {name} = {val};")
        elif kind == "long":
            lines.append(f"static const int64_t {name} = {val}LL;")
        elif kind == "template_hex":
            raw_bytes = [f"0x{val[k:k+2]}" for k in range(0, len(val), 2)]
            lines.append(f"static const uint8_t V116_TEMPLATE_BYTES[{len(raw_bytes)}] = {{")
            for k in range(0, len(raw_bytes), 24):
                lines.append("    " + ", ".join(raw_bytes[k:k+24]) + ("," if k + 24 < len(raw_bytes) else ""))
            lines.append("};")

    # Frame structs
    for fr in frames:
        lines.append(f"typedef struct {{")
        for n, ty in fr["params"]:
            lines.append(f"    {C_TYPE_MAP[ty]} {n};")
        for n, ty, _ in fr["fields"]:
            lines.append(f"    {C_TYPE_MAP[ty]} {n};")
        lines.append(f"}} {fr['name']};")

    # Forward declare wrappers & helpers needed across functions
    if is_v116:
        lines.append("static double algorithm_convert_process(SibPtr param_1, double param_2, double param_3, double param_4, int32_t param_5, SibPtr param_6, double param_7, double param_8);")
    lines.append("static int32_t Calibration_baseline(SibPtr param_1, double param_2, double param_3, double param_4, double param_5, double param_6, double param_7, double param_8, int32_t param_9);")
    lines.append("static double adjustment_range(SibPtr param_1, double param_2, double param_3, double param_4, double param_5, double param_6, double param_7, double param_8, double param_9, double param_10, double param_11, double param_12, double param_13, int32_t param_14, double param_15, double param_16, double param_17, double param_18, double param_19, double param_20, double param_21, double param_22, double param_23, double param_24, double param_25, int32_t param_26, double param_27, double param_28, double param_29, double param_30" + (", double param_31" if is_v116 else "") + ");")
    lines.append("static int32_t Clipping_filter(SibPtr param_1, SibPtr param_2, SibPtr param_3, double param_4, double param_5, double param_6, double param_7, double param_8, double param_9, double param_10, double param_11, double param_12, double param_13, int32_t param_14);")
    if is_v116:
        lines.append(V116A_C99_HELPERS)

    # Emit Step functions grouped cleanly by frame
    wrapper_by_frame = {w["frame_type"]: w for w in wrappers}
    steps_by_frame: Dict[str, list] = {}
    for st in steps:
        steps_by_frame.setdefault(st["frame_type"], []).append(st)

    for fr in frames:
        ftype = fr["name"]
        for st in steps_by_frame.get(ftype, []):
            lines.append(f"static int32_t {st['name']}({ftype} *f, int32_t pc) {{")
            lines.append("    switch (pc) {")
            for pc_val, stmt_asts, ret_ast in st["cases"]:
                lines.append(f"        case {pc_val}: {{")
                for sa in stmt_asts:
                    lines.append(f"            {emit_c99(sa)};")
                lines.append(f"            return {emit_c99(ret_ast)};")
                lines.append("        }")
            lines.append("        default: return C_DONE;")
            lines.append("    }")
            lines.append("}")

        w = wrapper_by_frame[ftype]
        sig_params = ", ".join(f"{C_TYPE_MAP[ty]} {n}" for n, ty in w["params"])
        lines.append(f"static {C_TYPE_MAP[w['ret_ty']]} {w['name']}({sig_params}) {{")
        lines.append(f"    {ftype} f = {{0}};")
        for (pn, _), arg_ast in zip(fr["params"], w["init_args"]):
            lines.append(f"    f.{pn} = {emit_c99(arg_ast)};")
        for fn, fty, _ in fr["fields"]:
            if fty == "ptr":
                lines.append(f"    f.{fn} = sib_empty_ptr();")
        lines.append(f"    int32_t pc = {w['init_pc']};")
        lines.append("    while (pc != C_DONE) {")
        lines.append("        switch (pc / 32) {")
        for c in range(w["max_chunk"] + 1):
            lines.append(f"            case {c}: pc = {w['step_prefix']}{c}(&f, pc); break;")
        lines.append("            default: return f.result;")
        lines.append("        }")
        lines.append("    }")
        lines.append("    return f.result;")
        lines.append("}")

    if is_v116:
        lines.append(V116A_C99_API)
    else:
        lines.append("""
void sib_v115g_clip_init(uint8_t *clip_buf, uint8_t *adj_buf, uint8_t *cal_buf) {
    memset(clip_buf, 0, SIB_V115G_CLIP_SIZE);
    memset(adj_buf, 0, SIB_V115G_ADJUSTMENT_SIZE);
    memset(cal_buf, 0, SIB_V115G_CALIBRATION_SIZE);
    SibPtr cp = sib_ptr(clip_buf, SIB_V115G_CLIP_SIZE);
    writeI64(sib_ptr_plus(cp, 0x000), 0x4120000042c80000LL);
    writeI64(sib_ptr_plus(cp, 0x134), 0x4120000041c80000LL);
    writeI64(sib_ptr_plus(cp, 0x13c), 0x4120000000000000LL);
    int32_t offs[] = {0x158, 0x15c, 0x160, 0x164, 0x178, 0x180, 0x274};
    for (int i = 0; i < 7; i++) writeF32(sib_ptr_plus(cp, offs[i]), 10.0);
    writeF32(sib_ptr_plus(cp, 0x1e4), 100.0);
    writeF32(sib_ptr_plus(cp, 0x208), 1.5);
    writeF32(sib_ptr_plus(cp, 0x20c), 1.5);
    writeI64(sib_ptr_plus(cp, 0x214), 0x4248000000000000LL);
    writeF32(sib_ptr_plus(cp, 0x21c), 50.0);
    writeF32(sib_ptr_plus(cp, 0x268), 100.0);

    SibPtr cal = sib_ptr(cal_buf, SIB_V115G_CALIBRATION_SIZE);
    writeI64(sib_ptr_plus(cal, 0x44), 0x0000000041a00000LL);
}

int32_t sib_v115g_clip_update(
    uint8_t *clip_buf, uint8_t *adj_buf, uint8_t *cal_buf,
    double adjusted, double f1, double f2, double f3, double f4, double f5,
    double tempRunningM20, double tempUpAverage, double tempDownAverage,
    double base, int32_t stageCount
) {
    return Clipping_filter(
        sib_ptr(clip_buf, SIB_V115G_CLIP_SIZE),
        sib_ptr(adj_buf, SIB_V115G_ADJUSTMENT_SIZE),
        sib_ptr(cal_buf, SIB_V115G_CALIBRATION_SIZE),
        adjusted, f1, f2, f3, f4, f5,
        tempRunningM20, tempUpAverage, tempDownAverage, base, stageCount
    );
}
""")
    return "\n".join(lines) + "\n"


CS_RUNTIME_PREAMBLE = """// AUTO-GENERATED by tools/transpile_sibionics.py from ctqvva/JugglucoNG (GPL-3.0).
using System;
using System.Runtime.InteropServices;

namespace ParityVerifier {
    [StructLayout(LayoutKind.Explicit)]
    internal struct FloatIntUnion {
        [FieldOffset(0)] public int i;
        [FieldOffset(0)] public float f;
    }

    [StructLayout(LayoutKind.Explicit)]
    internal struct DoubleLongUnion {
        [FieldOffset(0)] public long l;
        [FieldOffset(0)] public double d;
    }

    internal struct Ptr {
        public static readonly Ptr Empty = new Ptr(new byte[0], 0);
        public byte[] bytes;
        public int off;
        public Ptr(byte[] b, int o) { bytes = b; off = o; }
        public Ptr(byte[] b) { bytes = b; off = 0; }
        public Ptr plus(int delta) { return new Ptr(bytes, off + delta); }
    }

    internal static class Rt {
        public const int C_DONE = -1;
        public static int b(bool cond) { return cond ? 1 : 0; }
        public static int b(int cond) { return cond != 0 ? 1 : 0; }
        public static double f32(double v) { return (double)((float)v); }
        public static bool uLt(int a, int c) { return (uint)a < (uint)c; }
        public static bool uLe(int a, int c) { return (uint)a <= (uint)c; }
        public static bool uGt(int a, int c) { return (uint)a > (uint)c; }
        public static bool uGe(int a, int c) { return (uint)a >= (uint)c; }
        public static double u64ToDouble(long v) { return (double)((ulong)v); }
        public static bool sBorrow4(int a, int c) { int r = a - c; return ((a ^ c) & (a ^ r)) < 0; }

        public static int d2i(double x) {
            if (double.IsNaN(x)) return 0;
            if (x >= 2147483647.0) return 2147483647;
            if (x <= -2147483648.0) return int.MinValue;
            return (int)x;
        }
        public static long d2l(double x) {
            if (double.IsNaN(x)) return 0;
            if (x >= 9223372036854775807.0) return long.MaxValue;
            if (x <= -9223372036854775808.0) return long.MinValue;
            return (long)x;
        }

        public static int readI32(Ptr p) {
            return (p.bytes[p.off] & 0xff) | ((p.bytes[p.off + 1] & 0xff) << 8) |
                   ((p.bytes[p.off + 2] & 0xff) << 16) | (p.bytes[p.off + 3] << 24);
        }
        public static void writeI32(Ptr p, int value) {
            p.bytes[p.off] = (byte)(value & 0xff);
            p.bytes[p.off + 1] = (byte)((value >> 8) & 0xff);
            p.bytes[p.off + 2] = (byte)((value >> 16) & 0xff);
            p.bytes[p.off + 3] = (byte)((value >> 24) & 0xff);
        }
        public static long readI64(Ptr p) {
            long acc = 0;
            for (int i = 0; i < 8; i++) acc |= ((long)(p.bytes[p.off + i] & 0xff)) << (8 * i);
            return acc;
        }
        public static void writeI64(Ptr p, long value) {
            for (int i = 0; i < 8; i++) p.bytes[p.off + i] = (byte)((value >> (8 * i)) & 0xff);
        }
        public static double readF32(Ptr p) {
            FloatIntUnion u = new FloatIntUnion();
            u.i = readI32(p);
            return (double)u.f;
        }
        public static void writeF32(Ptr p, double value) {
            FloatIntUnion u = new FloatIntUnion();
            u.f = (float)value;
            writeI32(p, u.i);
        }
        public static double readF64(Ptr p) {
            return BitConverter.Int64BitsToDouble(readI64(p));
        }
        public static void writeF64(Ptr p, double value) {
            writeI64(p, BitConverter.DoubleToInt64Bits(value));
        }
        public static int floatToRawBits(float f) {
            FloatIntUnion u = new FloatIntUnion();
            u.f = f;
            return u.i;
        }
        public static float intBitsToFloat(int bits) {
            FloatIntUnion u = new FloatIntUnion();
            u.i = bits;
            return u.f;
        }
        public static float rf(Ptr p, int offset) { return (float)readF32(p.plus(offset)); }
        public static void wf(Ptr p, int offset, float v) { writeF32(p.plus(offset), (double)v); }
        public static int ri(Ptr p, int offset) { return readI32(p.plus(offset)); }
        public static void wi(Ptr p, int offset, int v) { writeI32(p.plus(offset), v); }
        public static bool isFinite(float v) { return !float.IsNaN(v) && !float.IsInfinity(v); }
        public static bool isFinite(double v) { return !double.IsNaN(v) && !double.IsInfinity(v); }
    }
}
"""

V116A_CS_HELPERS = """
        private static int Judgment_of_current_abnormality(Ptr p, double rawValue, double temperature, int index) {
            if (p.bytes.Length == 0) return 0;
            float raw = (float)rawValue;
            float temp = (float)temperature;
            int flag = (raw > 70f && index < 60) ? 1 : 0;
            float previous = Rt.rf(p, 0x0c);
            float mean = (previous + raw) * 0.5f;
            float a = previous - mean;
            float b_v = raw - mean;
            float variance = (a * a + b_v * b_v) * 0.5f;
            Rt.wi(p, 0x04, flag);
            Rt.wf(p, 0x08, previous);
            Rt.wf(p, 0x0c, raw);
            Rt.wf(p, 0x10, variance);
            if (
                (Math.Abs(Rt.rf(p, 0) - raw) > 3.5f && variance > 1f && index > 20 && flag == 0) ||
                (raw < 1f && index < 60) ||
                ((double)raw <= 0.11 && index < 2880) ||
                (temp < 29f && (double)raw <= 0.3 && index < 2880) ||
                (raw < 1f && index > 2879) ||
                (Rt.ri(p, 0x18) == 1 && Rt.rf(p, 0x1c) > 0f && index > 20 && Rt.rf(p, 0x1c) < raw)
            ) {
                flag = 1;
                Rt.wi(p, 0x04, 1);
            }
            if (
                (Rt.rf(p, 0x1c) < raw && index > 20 && flag == 0) ||
                (index < 21 && raw < 10f && Rt.rf(p, 0x1c) < raw)
            ) Rt.wf(p, 0x1c, raw);
            Rt.wf(p, 0, raw);
            Rt.wi(p, 0x18, flag);
            return flag;
        }

        private static int Abnormal_Judgement(Ptr p, double rawValue, double temperature, int index) {
            if (p.bytes.Length == 0) return 0;
            for (int offset = 0; offset <= 0x34; offset += 4) Rt.writeI32(p.plus(offset), Rt.readI32(p.plus(offset + 4)));
            int current = Judgment_of_current_abnormality(p.plus(0x44), rawValue, temperature, index);
            Rt.wf(p, 0x38, (float)current);
            Rt.wf(p, 0x3c, 0f);
            float abnormalCount = 0f;
            if (index > 14) {
                for (int offset = 0; offset <= 0x34; offset += 4) if (Rt.rf(p, offset) == 1f) abnormalCount += 1f;
                if (current == 1) abnormalCount += 1f;
                Rt.wf(p, 0x3c, abnormalCount);
            }
            int zeroStreak = ((float)rawValue == 0f) ? (Rt.ri(p, 0x40) + 1) : 0;
            Rt.wi(p, 0x40, zeroStreak);
            int result = ((float)temperature < 10f) ? 1 : (((float)temperature > 42f) ? 2 : 0);
            if (zeroStreak >= 2) return result | 0x10;
            if (abnormalCount >= 7f) result |= 0x20;
            return result;
        }

        private static double Abnormal_Value_Correction(Ptr p, double sensitivity, double rawValue, int index) {
            if (p.bytes.Length == 0) return 0.0;
            float raw = (float)rawValue;
            float[] old = new float[19];
            for (int i = 0; i < 19; i++) old[i] = Rt.rf(p, 0x10 + i * 4);
            for (int i = 0; i < 19; i++) Rt.wf(p, 0x0c + i * 4, old[i]);
            float result = raw;
            if (index > 20) {
                float previous = Rt.rf(p, 0x08);
                float delta = raw - previous;
                if (delta >= 1f && delta < 2f) {
                    result = (previous + raw) * 0.5f;
                } else if (delta <= -1f) {
                    float average = old[0] + 0f;
                    for (int i = 1; i < old.Length; i++) average += old[i];
                    average = (average + raw) / 20f;
                    if (average > previous) result = previous - 0.5f;
                    else if (average - raw < 3f && Math.Abs(raw - Rt.rf(p, 0x04)) < 0.5f) result = (average + raw) * 0.5f;
                    else result = average;
                } else if (delta >= 2f) {
                    if (delta > 8f && raw >= 35f) {
                        result = raw;
                    } else {
                        float average = old[0] + 0f;
                        for (int i = 1; i < old.Length; i++) average += old[i];
                        average = (average + raw) / 20f;
                        result = (average < previous) ? (previous + 0.3f) : average;
                    }
                }
            }
            Rt.wf(p, 0x58, raw);
            Rt.wf(p, 0x04, raw);
            Rt.wf(p, 0x08, result);
            return (double)result;
        }

        private static double Kalman_Filter(Ptr p, double measurementValue, int index) {
            if (p.bytes.Length == 0) return 0.0;
            float measurement = (float)measurementValue;
            if (index <= 1) {
                Rt.wf(p, 0, measurement);
                return (double)measurement;
            }
            float state = Rt.rf(p, 0);
            float pMinus = Rt.rf(p, 0x18) + Rt.rf(p, 0x14);
            float gain = pMinus / (pMinus + Rt.rf(p, 0x10));
            Rt.wf(p, 0x08, pMinus);
            Rt.wf(p, 0x0c, gain);
            float next = gain * (measurement - state) + state;
            Rt.wf(p, 0x04, state);
            Rt.wf(p, 0, next);
            Rt.wf(p, 0x18, pMinus * (1f - gain));
            return (double)next;
        }

        private static double temperature_compensation(Ptr p, double temperatureValue, double inputValue, int index) {
            float temperature = (float)temperatureValue;
            float input = (float)inputValue;
            float[] buffer = new float[10];
            for (int i = 0; i < 10; i++) buffer[i] = Rt.rf(p, i * 4);
            float lastAverage = Rt.rf(p, 0x28);
            for (int i = 0; i < 9; i++) Rt.wf(p, i * 4, buffer[i + 1]);

            float selectedTemperature;
            if (temperature >= 42f) {
                selectedTemperature = (Rt.isFinite(lastAverage) && lastAverage >= 10f && lastAverage <= 42f) ? lastAverage : 32.5f;
            } else if (Math.Abs(lastAverage - Rt.rf(p, 0x2c)) <= 5f) {
                selectedTemperature = Math.Max(temperature, 10f);
            } else {
                selectedTemperature = 31.5f;
            }
            Rt.wf(p, 0x24, selectedTemperature);
            Rt.wf(p, 0x28, Rt.rf(p, 0x2c));

            float average;
            if (index < 9) {
                average = (!Rt.isFinite(temperature) || temperature < 10f || temperature > 42f) ? 32.5f : temperature;
            } else {
                float total = buffer[1] + 0f;
                for (int i = 2; i <= 9; i++) total += buffer[i];
                average = (total + selectedTemperature) / 10f;
            }
            float runningSum = average + Rt.rf(p, 0x34);
            Rt.wf(p, 0x34, runningSum);
            Rt.wf(p, 0x2c, average);
            Rt.wf(p, 0x30, runningSum / (float)(index + 1));

            double x = (double)average;
            float polynomial = (float)(
                Math.Pow(x, 5.0) * 0.00002677628435776569 +
                Math.Pow(x, 3.0) * 0.061271119862794876 +
                average * -0.03786363f +
                x * x * -0.7637396454811096 +
                Math.Pow(x, 4.0) * -0.0019132299348711967 +
                Math.Pow(x, 6.0) * -0.00000013804908860493015 +
                65.21018525
            );
            return (double)((float)(((double)input - 0.5) * (34.2 - (double)polynomial) * 0.04 + (double)input));
        }

        private static double functionFilter(double inputValue, Ptr y, Ptr x, Ptr a, Ptr b_p, int index) {
            float input = (float)inputValue;
            if (index == 0) {
                float output = Rt.rf(b_p, 0) * input;
                Rt.wf(y, 0, output);
                Rt.wf(x, 0, input);
                return (double)output;
            }
            if (index == 1) {
                float output = (Rt.rf(b_p, 0) * input + Rt.rf(b_p, 4) * Rt.rf(x, 0)) - Rt.rf(a, 4) * Rt.rf(y, 0);
                Rt.wf(y, 4, output);
                Rt.wf(x, 4, input);
                return (double)output;
            }
            float output2 = ((Rt.rf(b_p, 0) * input + Rt.rf(b_p, 4) * Rt.rf(x, 4) + Rt.rf(b_p, 8) * Rt.rf(x, 0)) -
                Rt.rf(a, 4) * Rt.rf(y, 4)) - Rt.rf(a, 8) * Rt.rf(y, 0);
            float previousX = Rt.rf(x, 4);
            Rt.wf(y, 8, output2);
            Rt.wf(x, 4, input);
            Rt.wf(x, 0, previousX);
            Rt.wf(y, 0, Rt.rf(y, 4));
            Rt.wf(y, 4, output2);
            return (double)output2;
        }

        private static double ESA_Compensate(Ptr p, double currentValue, double compensationValue, int index) {
            float current = (float)currentValue;
            float compensation = (float)compensationValue;
            float a = Rt.rf(p, 4);
            float b_v = Rt.rf(p, 8);
            float c = Rt.rf(p, 0x0c);
            float d = Rt.rf(p, 0x10);
            Rt.wf(p, 0, a);
            Rt.wf(p, 4, b_v);
            Rt.wf(p, 8, c);
            Rt.wf(p, 0x0c, d);
            Rt.wf(p, 0x10, compensation);
            return (double)((a + 0f + b_v + c + d + compensation) / 5f + current);
        }

        private static readonly double[] V116_DECONVOLUTION = new double[] {
            0.212986954, -0.0156069197, -0.0116342456, -0.00867279838, -0.00646517451,
            -0.00481949149, -0.00359270964, -0.00267819938, -0.00199647318, -0.0014882767,
            -0.00110943843, -0.00082703048, -0.000616506464, -0.000459568035, -0.000342574398,
            -0.000255356686, -0.000190334098, -0.000141854993, -0.000105705658, -0.0000787440606,
            -0.0000586267495, -0.0000436051657, -0.0000323736611, -0.0000239560144, -0.0000176205797,
            -0.0000128166926, -0.00000912680852, -0.00000623020949, -0.0000038751286, -0.00000185686662
        };

        private static double Regular_deconvolution(Ptr p, double inputValue, int index) {
            float input = (float)inputValue;
            for (int offset = 0x08; offset < 0xf0; offset += 8) Rt.writeI64(p.plus(offset), Rt.readI64(p.plus(offset + 8)));
            Rt.writeF64(p.plus(0xf0), (double)input);
            float sum = 0f;
            int offset2 = 0xf0;
            for (int i = 0; i < V116_DECONVOLUTION.Length; i++) {
                sum = (float)((double)sum + Rt.readF64(p.plus(offset2)) * V116_DECONVOLUTION[i]);
                offset2 -= 8;
            }
            if (input < 3.5f) return (double)input;
            return (double)((float)((double)sum * ((input > 15.0) ? 6.65 : 6.7)));
        }

        private static int Arrow_direction(Ptr p, double inputValue, int index) {
            if (p.bytes.Length == 0) return 0;
            float rounded = (float)(Rt.d2i((double)((float)inputValue * 10f + 0.5f)) / 10f);
            float previousValue = Rt.rf(p, 0x0c);
            float delta = rounded - previousValue;
            double absolute = Math.Abs((double)delta);
            Rt.wf(p, 0x08, rounded);
            int direction;
            if (absolute >= 0.3) {
                if (absolute < 0.55) direction = (delta >= 0f) ? 1 : -1;
                else if (delta >= 0f) {
                    int prev = Rt.ri(p, 4);
                    direction = Rt.uLt(prev - 1, 2) ? 2 : 1;
                } else {
                    int prev = Rt.ri(p, 4);
                    direction = Rt.uLt(prev, -2) ? -1 : -2;
                }
            } else if (rounded < 4.5f && absolute >= 0.1) {
                direction = (delta >= 0f) ? 1 : -1;
            } else {
                direction = 0;
            }
            Rt.wi(p, 0, direction);
            int downCount = (delta < -0.1f) ? Rt.ri(p, 0x18) + 1 : 0;
            Rt.wi(p, 0x18, downCount);
            int upCount = (delta > 0.1f) ? Rt.ri(p, 0x14) + 1 : 0;
            Rt.wi(p, 0x14, upCount);
            int steadyCount = (direction == 0) ? Rt.ri(p, 0x1c) + 1 : 0;
            Rt.wi(p, 0x1c, steadyCount);
            if (upCount >= 2 && direction == 0) { direction = 1; Rt.wi(p, 0, 1); }
            if (downCount >= 2 && direction == 0) { direction = -1; Rt.wi(p, 0, -1); }
            int previousDirection = Rt.ri(p, 4);
            int stable = Rt.ri(p, 0x20);
            if (steadyCount >= 2) {
                if (previousDirection < -1) direction = -1;
                else if (previousDirection > 1) direction = 1;
                Rt.wi(p, 0, direction);
            }
            if (previousDirection == direction) {
                stable += 1;
            } else if (stable < 3) {
                stable = 0;
                previousDirection = direction;
            } else {
                direction = previousDirection;
                Rt.wi(p, 0, direction);
                stable = 0;
            }
            Rt.wi(p, 0x20, stable);
            if (index == 0) { direction = 5; Rt.wi(p, 0, 5); }
            Rt.wi(p, 4, direction);
            Rt.wf(p, 0x0c, rounded);
            Rt.wf(p, 0x10, previousValue);
            return direction;
        }

        private static float changeV116Sensitivity(float decodedValue) {
            double decoded = (double)decodedValue;
            if (decoded < 0.85) return 1.35f;
            if (decodedValue > 2.5f) return 1.45f;
            if (decoded < 0.9) return 0.93f;
            if (decodedValue < 1f) return 1.02f;
            if (decoded < 1.1) return 1.12f;
            if (decoded < 1.2) return 1.22f;
            double m = 0.89;
            if (decoded < 1.3) m = 0.95;
            else if (decoded < 1.4) m = 0.93;
            else if (decoded < 1.5) m = 0.92;
            else if (decoded < 1.6) m = 0.92;
            else if (decoded < 1.7) m = 0.92;
            else if (decoded < 1.8) m = 0.91;
            else if (decoded < 1.9) m = 0.9;
            return (float)(decoded * m);
        }
"""

V116A_CS_CLASS_BODY = """
        private const int CONTEXT_SIZE = 0x9ac;
        private const int SNAPSHOT_MAGIC = 0x53313136;
        private const int SNAPSHOT_VERSION = 2;
        private const int CONTEXT_ONLY_SNAPSHOT_VERSION = 1;
        private const int HEADER_SIZE = 12;
        private const int HELD_STATE_SIZE = 16;
        private const int ESA_BUFFER_OFFSET = 0x538;
        private const int ESA_BUFFER_SLOTS = 5;
        private const int DECONVOLUTION_INPUT_OFFSET = 0x858 + 0xf0;

        private float decodedSensitivity;
        private byte[] context;
        private float heldCalibrationOffsetMmol;
        private long lastStageEsaBits;
        private bool hasStageState;
        public bool HasObservation;
        public float ObsCalibratedMmol;
        public float ObsChemicalMmol;
        public float ObsCompMmol;
        public float ObsActiveSensitivity;
        public float ObsFactorySensitivity;
        public int ObsAgeMinutes;

        public ExactV116ACore(float decodedSensitivity) {
            this.decodedSensitivity = decodedSensitivity;
            this.context = newContext(decodedSensitivity);
        }

        public void Reset() {
            context = newContext(decodedSensitivity);
            heldCalibrationOffsetMmol = 0f;
            lastStageEsaBits = 0L;
            hasStageState = false;
            HasObservation = false;
        }

        private static byte[] newContext(float decodedSensitivity) {
            byte[] bytes = new byte[CONTEXT_SIZE];
            for (int i = 0; i < CONTEXT_SIZE; i++) {
                bytes[i] = Convert.ToByte(V116_TEMPLATE_HEX.Substring(i * 2, 2), 16);
            }
            Rt.writeF32(new Ptr(bytes).plus(0xdc), (double)changeV116Sensitivity(decodedSensitivity));
            return bytes;
        }

        public float? Process(float rawMmol, float temperatureC, int index) {
            if (!Rt.isFinite(rawMmol) || rawMmol <= 0f || !Rt.isFinite(temperatureC) || index < 1) {
                HasObservation = false;
                return null;
            }
            Ptr trend = new Ptr(new byte[4]);
            float output = (float)algorithm_convert_process(
                new Ptr(context), (double)rawMmol, (double)temperatureC, 0.0,
                index, trend, 4.4, 11.1
            );
            Ptr ptr = new Ptr(context);
            float filtered = (float)Rt.readF32(ptr.plus(0x158));
            float avgTemp = (float)Rt.readF32(ptr.plus(0x9a0));
            float compensated = temperatureCompensatedValue(filtered, avgTemp);
            float activeSens = (float)Rt.readF32(ptr.plus(0xdc));
            float chemical = (Rt.isFinite(activeSens) && activeSens > 0f) ? Math.Max(compensated / activeSens, 0f) : float.NaN;

            double stageEsa = Rt.readF64(ptr.plus(DECONVOLUTION_INPUT_OFFSET));
            long stageEsaBits = BitConverter.DoubleToInt64Bits(stageEsa);
            float stageCal = (float)stageEsa;
            if (stageEsaBits != lastStageEsaBits && Rt.isFinite(stageCal) && stageCal > 0f && Rt.isFinite(chemical)) {
                lastStageEsaBits = stageEsaBits;
                heldCalibrationOffsetMmol = stageCal - chemical;
                hasStageState = true;
            }
            HasObservation = false;
            if (hasStageState && Rt.isFinite(chemical) && Rt.isFinite(activeSens) && activeSens > 0f) {
                float calibrated = chemical + heldCalibrationOffsetMmol;
                if (Rt.isFinite(calibrated) && calibrated > 0f) {
                    float compSum = 0f;
                    for (int s = 0; s < ESA_BUFFER_SLOTS; s++) compSum += (float)Rt.readF32(ptr.plus(ESA_BUFFER_OFFSET + s * 4));
                    HasObservation = true;
                    ObsCalibratedMmol = calibrated;
                    ObsChemicalMmol = chemical;
                    ObsCompMmol = compSum / (float)ESA_BUFFER_SLOTS;
                    ObsActiveSensitivity = activeSens;
                    ObsFactorySensitivity = changeV116Sensitivity(decodedSensitivity);
                    ObsAgeMinutes = index;
                }
            }
            if (Rt.isFinite(output) && output > 0f) return output;
            return null;
        }

        private static float temperatureCompensatedValue(float input, float averageTemperature) {
            if (!Rt.isFinite(input) || !Rt.isFinite(averageTemperature)) return float.NaN;
            double x = (double)averageTemperature;
            double poly =
                x * -0.03786363 +
                x * x * -0.7637396454811096 +
                Math.Pow(x, 3.0) * 0.061271119862794876 +
                Math.Pow(x, 4.0) * -0.0019132299348711967 +
                Math.Pow(x, 5.0) * 0.00002677628435776569 +
                Math.Pow(x, 6.0) * -0.00000013804908860493015 +
                65.21018525;
            return (float)(((double)input - 0.5) * (34.2 - poly) * 0.04 + (double)input);
        }

        public string StateHash() {
            ulong hash = 1469598103934665603UL;
            for (int i = 0; i < context.Length; i++) {
                hash ^= (ulong)context[i];
                hash *= 1099511628211UL;
            }
            return hash.ToString("x16");
        }

        public byte[] Snapshot() {
            byte[] output = new byte[HEADER_SIZE + context.Length + HELD_STATE_SIZE];
            Ptr hdr = new Ptr(output);
            Rt.writeI32(hdr, SNAPSHOT_MAGIC);
            Rt.writeI32(hdr.plus(4), SNAPSHOT_VERSION);
            Rt.writeI32(hdr.plus(8), Rt.floatToRawBits(decodedSensitivity));
            Array.Copy(context, 0, output, HEADER_SIZE, context.Length);
            Ptr held = new Ptr(output).plus(HEADER_SIZE + context.Length);
            Rt.writeI32(held, Rt.floatToRawBits(heldCalibrationOffsetMmol));
            Rt.writeI64(held.plus(4), lastStageEsaBits);
            Rt.writeI32(held.plus(12), hasStageState ? 1 : 0);
            return output;
        }

        public bool Restore(byte[] snapshot) {
            if (snapshot == null || snapshot.Length < HEADER_SIZE) return false;
            Ptr hdr = new Ptr(snapshot);
            if (Rt.readI32(hdr) != SNAPSHOT_MAGIC) return false;
            int version = Rt.readI32(hdr.plus(4));
            int expected = (version == SNAPSHOT_VERSION)
                ? (HEADER_SIZE + CONTEXT_SIZE + HELD_STATE_SIZE)
                : ((version == CONTEXT_ONLY_SNAPSHOT_VERSION) ? (HEADER_SIZE + CONTEXT_SIZE) : -1);
            if (snapshot.Length != expected) return false;
            if (Rt.readI32(hdr.plus(8)) != Rt.floatToRawBits(decodedSensitivity)) return false;
            context = new byte[CONTEXT_SIZE];
            Array.Copy(snapshot, HEADER_SIZE, context, 0, CONTEXT_SIZE);
            if (version == SNAPSHOT_VERSION) {
                Ptr held = new Ptr(snapshot).plus(HEADER_SIZE + CONTEXT_SIZE);
                heldCalibrationOffsetMmol = Rt.intBitsToFloat(Rt.readI32(held));
                lastStageEsaBits = Rt.readI64(held.plus(4));
                hasStageState = (Rt.readI32(held.plus(12)) != 0);
            } else {
                heldCalibrationOffsetMmol = 0f;
                lastStageEsaBits = BitConverter.DoubleToInt64Bits(Rt.readF64(new Ptr(context).plus(DECONVOLUTION_INPUT_OFFSET)));
                hasStageState = false;
            }
            HasObservation = false;
            return true;
        }
"""

V115G_CLIP_CS_CLASS_BODY = """
        private const int CLIP_SIZE = 0x4e4;
        private const int ADJUSTMENT_SIZE = 0x400;
        private const int CALIBRATION_SIZE = 0x4c;
        private const int HEADER_SIZE = 20;
        private const int SNAPSHOT_SIZE = HEADER_SIZE + CLIP_SIZE + ADJUSTMENT_SIZE + CALIBRATION_SIZE;
        private const int SNAPSHOT_MAGIC = 0x53434c50;
        private const int SNAPSHOT_VERSION = 2;

        private readonly Ptr clip = new Ptr(new byte[CLIP_SIZE]);
        private readonly Ptr adjustment = new Ptr(new byte[ADJUSTMENT_SIZE]);
        private readonly Ptr calibration = new Ptr(new byte[CALIBRATION_SIZE]);

        public ExactV115GClip() {
            Rt.writeI64(clip.plus(0x000), 0x4120000042c80000L);
            Rt.writeI64(clip.plus(0x134), 0x4120000041c80000L);
            Rt.writeI64(clip.plus(0x13c), 0x4120000000000000L);
            int[] offs = new int[] { 0x158, 0x15c, 0x160, 0x164, 0x178, 0x180, 0x274 };
            for (int i = 0; i < offs.Length; i++) Rt.writeF32(clip.plus(offs[i]), 10.0);
            Rt.writeF32(clip.plus(0x1e4), 100.0);
            Rt.writeF32(clip.plus(0x208), 1.5);
            Rt.writeF32(clip.plus(0x20c), 1.5);
            Rt.writeI64(clip.plus(0x214), 0x4248000000000000L);
            Rt.writeF32(clip.plus(0x21c), 50.0);
            Rt.writeF32(clip.plus(0x268), 100.0);
            Rt.writeI64(calibration.plus(0x44), 0x0000000041a00000L);
        }

        public float InitialSensitivity() { return (float)Rt.readF32(clip.plus(0x20c)); }
        public float ActiveSensitivity() { return (float)Rt.readF32(clip.plus(0x208)); }
        public float CompensationSize() { return (float)Rt.readF32(clip.plus(0x250)); }
        public float FloatAt(int offset) { return (float)Rt.readF32(clip.plus(offset)); }
        public int IntAt(int offset) { return Rt.readI32(clip.plus(offset)); }

        public void Update(
            float adjusted, float filter1, float filter2, float filter3, float filter4, float filter5,
            float tempRunningM20, float tempUpAverage, float tempDownAverage, float @base, int stageCount
        ) {
            Clipping_filter(
                clip, adjustment, calibration,
                (double)adjusted, (double)filter1, (double)filter2,
                (double)filter3, (double)filter4, (double)filter5,
                (double)tempRunningM20, (double)tempUpAverage, (double)tempDownAverage,
                (double)@base, stageCount
            );
        }

        public byte[] Snapshot() {
            byte[] @out = new byte[SNAPSHOT_SIZE];
            Ptr hdr = new Ptr(@out);
            Rt.writeI32(hdr.plus(0), SNAPSHOT_MAGIC);
            Rt.writeI32(hdr.plus(4), SNAPSHOT_VERSION);
            Rt.writeI32(hdr.plus(8), CLIP_SIZE);
            Rt.writeI32(hdr.plus(12), ADJUSTMENT_SIZE);
            Rt.writeI32(hdr.plus(16), CALIBRATION_SIZE);
            Array.Copy(clip.bytes, 0, @out, HEADER_SIZE, CLIP_SIZE);
            Array.Copy(adjustment.bytes, 0, @out, HEADER_SIZE + CLIP_SIZE, ADJUSTMENT_SIZE);
            Array.Copy(calibration.bytes, 0, @out, HEADER_SIZE + CLIP_SIZE + ADJUSTMENT_SIZE, CALIBRATION_SIZE);
            return @out;
        }

        public bool Restore(byte[] snapshot) {
            if (snapshot == null || snapshot.Length != SNAPSHOT_SIZE) return false;
            Ptr hdr = new Ptr(snapshot);
            if (Rt.readI32(hdr.plus(0)) != SNAPSHOT_MAGIC ||
                Rt.readI32(hdr.plus(4)) != SNAPSHOT_VERSION ||
                Rt.readI32(hdr.plus(8)) != CLIP_SIZE ||
                Rt.readI32(hdr.plus(12)) != ADJUSTMENT_SIZE ||
                Rt.readI32(hdr.plus(16)) != CALIBRATION_SIZE) return false;
            Array.Copy(snapshot, HEADER_SIZE, clip.bytes, 0, CLIP_SIZE);
            Array.Copy(snapshot, HEADER_SIZE + CLIP_SIZE, adjustment.bytes, 0, ADJUSTMENT_SIZE);
            Array.Copy(snapshot, HEADER_SIZE + CLIP_SIZE + ADJUSTMENT_SIZE, calibration.bytes, 0, CALIBRATION_SIZE);
            return true;
        }
"""


def generate_cs_file(meta: dict, frames: list, steps: list, wrappers: list, is_v116: bool) -> str:
    lines: List[str] = []
    cls_name = "ExactV116ACore" if is_v116 else "ExactV115GClip"
    if is_v116:
        lines.append(CS_RUNTIME_PREAMBLE)
    else:
        lines.append("// AUTO-GENERATED by tools/transpile_sibionics.py from ctqvva/JugglucoNG (GPL-3.0).")
        lines.append("using System;")
    lines.append("namespace ParityVerifier {")
    lines.append(f"    internal sealed class {cls_name} {{")

    # Constants
    for kind, name, val in meta["consts"]:
        if kind == "arr":
            lines.append(f"        private static readonly double[] {name} = new double[] {{ {val} }};")
        elif kind == "double":
            lines.append(f"        private const double {name} = {val};")
        elif kind == "long":
            lines.append(f"        private const long {name} = {val}L;")
        elif kind == "template_hex":
            lines.append(f"        private const string V116_TEMPLATE_HEX = \"{val}\";")

    # Frame classes
    for fr in frames:
        lines.append(f"        private sealed class {fr['name']} {{")
        for n, ty in fr["params"]:
            lines.append(f"            public {CS_TYPE_MAP[ty]} {n};")
        for n, ty, init_val in fr["fields"]:
            cs_init = "Ptr.Empty" if ty == "ptr" else ("0L" if ty == "long" else ("0.0" if ty == "double" else "0"))
            lines.append(f"            public {CS_TYPE_MAP[ty]} {n} = {cs_init};")
        lines.append("        }")

    # Inject Runtime/Helper delegates onto Rt / class methods
    if is_v116:
        lines.append(V116A_CS_HELPERS)
        lines.append(V116A_CS_CLASS_BODY)
    else:
        lines.append(V115G_CLIP_CS_CLASS_BODY)

    # Helpers forwarding to Rt inside class so emitted expressions `b(...)`, `readI32(...)`, etc. resolve directly
    lines.append("""
        private static int b(bool v) { return Rt.b(v); }
        private static int b(int v) { return Rt.b(v); }
        private static double f32(double v) { return Rt.f32(v); }
        private static bool uLt(int a, int c) { return Rt.uLt(a, c); }
        private static bool uLe(int a, int c) { return Rt.uLe(a, c); }
        private static bool uGt(int a, int c) { return Rt.uGt(a, c); }
        private static bool uGe(int a, int c) { return Rt.uGe(a, c); }
        private static double u64ToDouble(long v) { return Rt.u64ToDouble(v); }
        private static bool sBorrow4(int a, int c) { return Rt.sBorrow4(a, c); }
        private static int d2i(double x) { return Rt.d2i(x); }
        private static long d2l(double x) { return Rt.d2l(x); }
        private static int readI32(Ptr p) { return Rt.readI32(p); }
        private static void writeI32(Ptr p, int v) { Rt.writeI32(p, v); }
        private static long readI64(Ptr p) { return Rt.readI64(p); }
        private static void writeI64(Ptr p, long v) { Rt.writeI64(p, v); }
        private static double readF32(Ptr p) { return Rt.readF32(p); }
        private static void writeF32(Ptr p, double v) { Rt.writeF32(p, v); }
        private static double readF64(Ptr p) { return Rt.readF64(p); }
        private static void writeF64(Ptr p, double v) { Rt.writeF64(p, v); }
        private static int error(string msg) { throw new InvalidOperationException(msg); }
        private const int C_DONE = Rt.C_DONE;
""")

    wrapper_by_frame = {w["frame_type"]: w for w in wrappers}
    steps_by_frame: Dict[str, list] = {}
    for st in steps:
        steps_by_frame.setdefault(st["frame_type"], []).append(st)

    for fr in frames:
        ftype = fr["name"]
        for st in steps_by_frame.get(ftype, []):
            lines.append(f"        private static int {st['name']}({ftype} f, int pc) {{")
            lines.append("            switch (pc) {")
            for pc_val, stmt_asts, ret_ast in st["cases"]:
                lines.append(f"                case {pc_val}: {{")
                for sa in stmt_asts:
                    lines.append(f"                    {emit_cs(sa)};")
                lines.append(f"                    return {emit_cs(ret_ast)};")
                lines.append("                }")
            lines.append("                default: throw new InvalidOperationException(\"bad C state: \" + pc);")
            lines.append("            }")
            lines.append("        }")

        w = wrapper_by_frame[ftype]
        sig_params = ", ".join(f"{CS_TYPE_MAP[ty]} {n}" for n, ty in w["params"])
        lines.append(f"        private static {CS_TYPE_MAP[w['ret_ty']]} {w['name']}({sig_params}) {{")
        lines.append(f"            {ftype} f = new {ftype}();")
        for (pn, _), arg_ast in zip(fr["params"], w["init_args"]):
            lines.append(f"            f.{pn} = {emit_cs(arg_ast)};")
        lines.append(f"            int pc = {w['init_pc']};")
        lines.append("            while (pc != C_DONE) {")
        lines.append("                switch (pc / 32) {")
        for c in range(w["max_chunk"] + 1):
            lines.append(f"                    case {c}: pc = {w['step_prefix']}{c}(f, pc); break;")
        lines.append("                    default: throw new InvalidOperationException(\"bad C chunk: \" + pc);")
        lines.append("                }")
        lines.append("            }")
        lines.append("            return f.result;")
        lines.append("        }")

    lines.append("    }")
    lines.append("}")
    return "\n".join(lines) + "\n"


def main() -> int:
    OUT_C_DIR.mkdir(parents=True, exist_ok=True)
    OUT_CS_DIR.mkdir(parents=True, exist_ok=True)

    print("Parsing SibionicsExactV116A.kt...")
    v116_text = V116A_KT.read_text(encoding="utf-8")
    m116, f116, s116, w116 = parse_kotlin_generated_sections(v116_text)
    print(f"  V116A: {len(f116)} frames, {len(s116)} step chunks, {len(w116)} dispatchers")

    print("Parsing SibionicsExactV115GClip.kt...")
    v115_text = V115G_CLIP_KT.read_text(encoding="utf-8")
    m115, f115, s115, w115 = parse_kotlin_generated_sections(v115_text)
    print(f"  V115GClip: {len(f115)} frames, {len(s115)} step chunks, {len(w115)} dispatchers")

    (OUT_C_DIR / "sibionics_v116a.c").write_text(generate_c99_file(m116, f116, s116, w116, is_v116=True), encoding="utf-8")
    (OUT_C_DIR / "sibionics_v115g_clip.c").write_text(generate_c99_file(m115, f115, s115, w115, is_v116=False), encoding="utf-8")
    (OUT_CS_DIR / "GeneratedV116A.cs").write_text(generate_cs_file(m116, f116, s116, w116, is_v116=True), encoding="utf-8")
    (OUT_CS_DIR / "GeneratedV115GClip.cs").write_text(generate_cs_file(m115, f115, s115, w115, is_v116=False), encoding="utf-8")
    print("Transpilation completed successfully.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
