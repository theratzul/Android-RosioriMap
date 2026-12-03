#!/usr/bin/env python3
"""
Minimal, spec-compliant W3C WebAssembly 1.0 MVP Text Format (.wat) -> Binary (.wasm) compiler.
Zero external dependencies; supports modules, memory, globals, data segments, typed funcs,
named locals/params/labels, flat and folded S-expressions, and WASM 1.0 MVP instructions.
"""
from __future__ import annotations

import math
import struct
import sys
from pathlib import Path
from typing import Any


VAL_TYPES = {
    "i32": 0x7F,
    "i64": 0x7E,
    "f32": 0x7D,
    "f64": 0x7C,
}

# (opcode, natural_align_bytes)
MEM_OPS: dict[str, tuple[int, int]] = {
    "i32.load": (0x28, 4),
    "i64.load": (0x29, 8),
    "f32.load": (0x2A, 4),
    "f64.load": (0x2B, 8),
    "i32.load8_s": (0x2C, 1),
    "i32.load8_u": (0x2D, 1),
    "i32.load16_s": (0x2E, 2),
    "i32.load16_u": (0x2F, 2),
    "i32.store": (0x36, 4),
    "i64.store": (0x37, 8),
    "f32.store": (0x38, 4),
    "f64.store": (0x39, 8),
    "i32.store8": (0x3A, 1),
    "i32.store16": (0x3B, 2),
}

SIMPLE_OPS: dict[str, bytes] = {
    "unreachable": bytes([0x00]),
    "nop": bytes([0x01]),
    "return": bytes([0x0F]),
    "drop": bytes([0x1A]),
    "select": bytes([0x1B]),
    "memory.size": bytes([0x3F, 0x00]),
    "memory.grow": bytes([0x40, 0x00]),
    "i32.eqz": bytes([0x45]),
    "i32.eq": bytes([0x46]),
    "i32.ne": bytes([0x47]),
    "i32.lt_s": bytes([0x48]),
    "i32.lt_u": bytes([0x49]),
    "i32.gt_s": bytes([0x4A]),
    "i32.gt_u": bytes([0x4B]),
    "i32.le_s": bytes([0x4C]),
    "i32.le_u": bytes([0x4D]),
    "i32.ge_s": bytes([0x4E]),
    "i32.ge_u": bytes([0x4F]),
    "f64.eq": bytes([0x61]),
    "f64.ne": bytes([0x62]),
    "f64.lt": bytes([0x63]),
    "f64.gt": bytes([0x64]),
    "f64.le": bytes([0x65]),
    "f64.ge": bytes([0x66]),
    "i32.clz": bytes([0x67]),
    "i32.ctz": bytes([0x68]),
    "i32.popcnt": bytes([0x69]),
    "i32.add": bytes([0x6A]),
    "i32.sub": bytes([0x6B]),
    "i32.mul": bytes([0x6C]),
    "i32.div_s": bytes([0x6D]),
    "i32.div_u": bytes([0x6E]),
    "i32.rem_s": bytes([0x6F]),
    "i32.rem_u": bytes([0x70]),
    "i32.and": bytes([0x71]),
    "i32.or": bytes([0x72]),
    "i32.xor": bytes([0x73]),
    "i32.shl": bytes([0x74]),
    "i32.shr_s": bytes([0x75]),
    "i32.shr_u": bytes([0x76]),
    "f64.abs": bytes([0x99]),
    "f64.neg": bytes([0x9A]),
    "f64.ceil": bytes([0x9B]),
    "f64.floor": bytes([0x9C]),
    "f64.trunc": bytes([0x9D]),
    "f64.nearest": bytes([0x9E]),
    "f64.sqrt": bytes([0x9F]),
    "f64.add": bytes([0xA0]),
    "f64.sub": bytes([0xA1]),
    "f64.mul": bytes([0xA2]),
    "f64.div": bytes([0xA3]),
    "f64.min": bytes([0xA4]),
    "f64.max": bytes([0xA5]),
    "i32.trunc_f64_s": bytes([0xAA]),
    "f64.convert_i32_s": bytes([0xB7]),
    "f64.convert_i32_u": bytes([0xB8]),
}


def uleb128(n: int) -> bytes:
    if n < 0:
        raise ValueError(f"uleb128 requires non-negative int, got {n}")
    out = bytearray()
    while True:
        byte = n & 0x7F
        n >>= 7
        if n != 0:
            byte |= 0x80
        out.append(byte)
        if n == 0:
            break
    return bytes(out)


def sleb128(n: int) -> bytes:
    out = bytearray()
    more = True
    while more:
        byte = n & 0x7F
        n >>= 7
        if (n == 0 and (byte & 0x40) == 0) or (n == -1 and (byte & 0x40) != 0):
            more = False
        else:
            byte |= 0x80
        out.append(byte)
    return bytes(out)


def encode_str(s: str) -> bytes:
    raw = s.encode("utf-8")
    return uleb128(len(raw)) + raw


def encode_vec(items: list[bytes]) -> bytes:
    return uleb128(len(items)) + b"".join(items)


def encode_section(sec_id: int, payload: bytes) -> bytes:
    return bytes([sec_id]) + uleb128(len(payload)) + payload


class StrLit(bytes):
    """Distinguishes quoted string literals from bare symbols."""


def tokenize(src: str) -> list[Any]:
    tokens: list[Any] = []
    i = 0
    n = len(src)
    while i < n:
        ch = src[i]
        if ch.isspace():
            i += 1
        elif ch == ";" and i + 1 < n and src[i + 1] == ";":
            while i < n and src[i] != "\n":
                i += 1
        elif ch == "(" and i + 1 < n and src[i + 1] == ";":
            depth = 1
            i += 2
            while i < n and depth > 0:
                if src[i : i + 2] == "(;":
                    depth += 1
                    i += 2
                elif src[i : i + 2] == ";)":
                    depth -= 1
                    i += 2
                else:
                    i += 1
            if depth != 0:
                raise SyntaxError("Unterminated block comment")
        elif ch in ("(", ")"):
            tokens.append(ch)
            i += 1
        elif ch == '"':
            i += 1
            buf = bytearray()
            while i < n and src[i] != '"':
                if src[i] == "\\":
                    i += 1
                    if i >= n:
                        raise SyntaxError("Unterminated string escape")
                    esc = src[i]
                    if esc == "n":
                        buf.append(0x0A)
                    elif esc == "r":
                        buf.append(0x0D)
                    elif esc == "t":
                        buf.append(0x09)
                    elif esc == "\\":
                        buf.append(0x5C)
                    elif esc == '"':
                        buf.append(0x22)
                    elif esc == "'":
                        buf.append(0x27)
                    elif esc in "0123456789abcdefABCDEF" and i + 1 < n:
                        buf.append(int(src[i : i + 2], 16))
                        i += 1
                    else:
                        raise SyntaxError(f"Unknown string escape \\{esc}")
                    i += 1
                else:
                    # UTF-8 character
                    ch_bytes = src[i].encode("utf-8")
                    buf.extend(ch_bytes)
                    i += 1
            if i >= n or src[i] != '"':
                raise SyntaxError("Unterminated string literal")
            i += 1
            tokens.append(StrLit(buf))
        else:
            j = i
            while j < n and not src[j].isspace() and src[j] not in ("(", ")", '"'):
                if src[j : j + 2] == ";;" or src[j : j + 2] == "(;":
                    break
                j += 1
            tokens.append(src[i:j])
            i = j
    return tokens


def parse_sexprs(tokens: list[Any]) -> list[Any]:
    stack: list[list[Any]] = [[]]
    for tok in tokens:
        if tok == "(":
            lst: list[Any] = []
            stack[-1].append(lst)
            stack.append(lst)
        elif tok == ")":
            if len(stack) == 1:
                raise SyntaxError("Unexpected ')'")
            stack.pop()
        else:
            stack[-1].append(tok)
    if len(stack) != 1:
        raise SyntaxError("Unclosed '('")
    return stack[0]


def parse_int(tok: str) -> int:
    tok = tok.replace("_", "")
    return int(tok, 0)


def parse_float(tok: str) -> float:
    tok = tok.replace("_", "")
    if tok in ("inf", "+inf"):
        return float("inf")
    if tok == "-inf":
        return float("-inf")
    if tok == "nan":
        return float("nan")
    return float(tok)


def is_var_ref(tok: Any) -> bool:
    return isinstance(tok, str) and not isinstance(tok, StrLit)


def compile_wat(src: str) -> bytes:
    forms = parse_sexprs(tokenize(src))
    if len(forms) != 1 or not isinstance(forms[0], list) or forms[0][0] != "module":
        raise SyntaxError("Expected top-level (module ...)")
    mod_items = forms[0][1:]

    memories: list[tuple[int, int | None]] = []
    globals_list: list[dict[str, Any]] = []
    global_names: dict[str, int] = {}
    funcs: list[dict[str, Any]] = []
    func_names: dict[str, int] = {}
    exports: list[tuple[str, int, int]] = []  # (name, kind, idx)
    data_segments: list[tuple[int, bytes]] = []

    # Pass 1: collect declarations, names, signatures, exports, globals, memories, data
    for item in mod_items:
        if not isinstance(item, list) or not item:
            raise SyntaxError(f"Unexpected module item: {item}")
        head = item[0]
        if head == "memory":
            idx = len(memories)
            pos = 1
            if pos < len(item) and is_var_ref(item[pos]) and item[pos].startswith("$"):
                pos += 1
            if pos < len(item) and isinstance(item[pos], list) and item[pos][0] == "export":
                exports.append((item[pos][1].decode("utf-8"), 0x02, idx))
                pos += 1
            min_p = parse_int(item[pos])
            max_p = parse_int(item[pos + 1]) if pos + 1 < len(item) else None
            memories.append((min_p, max_p))
        elif head == "global":
            idx = len(globals_list)
            pos = 1
            if pos < len(item) and is_var_ref(item[pos]) and item[pos].startswith("$"):
                global_names[item[pos]] = idx
                pos += 1
            if pos < len(item) and isinstance(item[pos], list) and item[pos][0] == "export":
                exports.append((item[pos][1].decode("utf-8"), 0x03, idx))
                pos += 1
            type_form = item[pos]
            pos += 1
            if isinstance(type_form, list) and type_form[0] == "mut":
                mut = 1
                vtype = type_form[1]
            else:
                mut = 0
                vtype = type_form
            init_expr = item[pos]
            globals_list.append({"type": vtype, "mut": mut, "init": init_expr})
        elif head == "func":
            idx = len(funcs)
            pos = 1
            fname = None
            if pos < len(item) and is_var_ref(item[pos]) and item[pos].startswith("$"):
                fname = item[pos]
                if fname in func_names:
                    raise ValueError(f"Duplicate func name {fname}")
                func_names[fname] = idx
                pos += 1
            f_exports: list[str] = []
            while pos < len(item) and isinstance(item[pos], list) and item[pos][0] == "export":
                f_exports.append(item[pos][1].decode("utf-8"))
                pos += 1
            for ex_name in f_exports:
                exports.append((ex_name, 0x00, idx))
            params: list[tuple[str | None, str]] = []
            results: list[str] = []
            locals_decl: list[tuple[str | None, str]] = []
            while pos < len(item) and isinstance(item[pos], list) and item[pos][0] in ("param", "result", "local"):
                sub = item[pos]
                kind = sub[0]
                if kind == "param":
                    if len(sub) >= 2 and sub[1].startswith("$"):
                        params.append((sub[1], sub[2]))
                    else:
                        for t in sub[1:]:
                            params.append((None, t))
                elif kind == "result":
                    for t in sub[1:]:
                        results.append(t)
                elif kind == "local":
                    if len(sub) >= 2 and sub[1].startswith("$"):
                        locals_decl.append((sub[1], sub[2]))
                    else:
                        for t in sub[1:]:
                            locals_decl.append((None, t))
                pos += 1
            body = item[pos:]
            funcs.append({
                "name": fname,
                "params": params,
                "results": results,
                "locals": locals_decl,
                "body": body,
            })
        elif head == "export":
            ex_name = item[1].decode("utf-8")
            desc = item[2]
            kind_map = {"func": 0x00, "memory": 0x02, "global": 0x03}
            kind = kind_map[desc[0]]
            ref = desc[1]
            if desc[0] == "func":
                target_idx = func_names[ref] if ref.startswith("$") else parse_int(ref)
            elif desc[0] == "global":
                target_idx = global_names[ref] if ref.startswith("$") else parse_int(ref)
            else:
                target_idx = 0
            exports.append((ex_name, kind, target_idx))
        elif head == "data":
            offset_expr = item[1]
            if not isinstance(offset_expr, list) or offset_expr[0] != "i32.const":
                raise SyntaxError(f"Unsupported data offset expr: {offset_expr}")
            offset = parse_int(offset_expr[1])
            payload = b"".join(bytes(x) for x in item[2:])
            data_segments.append((offset, payload))
        else:
            raise SyntaxError(f"Unsupported module section: {head}")

    # Deduplicate function types
    types_list: list[tuple[tuple[str, ...], tuple[str, ...]]] = []
    type_map: dict[tuple[tuple[str, ...], tuple[str, ...]], int] = {}
    func_type_indices: list[int] = []
    for f in funcs:
        sig = (tuple(t for _, t in f["params"]), tuple(f["results"]))
        if sig not in type_map:
            type_map[sig] = len(types_list)
            types_list.append(sig)
        func_type_indices.append(type_map[sig])

    # Compile global initializers
    def compile_const_expr(expr: Any) -> bytes:
        if not isinstance(expr, list) or not expr:
            raise SyntaxError(f"Invalid const expr: {expr}")
        op = expr[0]
        if op == "i32.const":
            return bytes([0x41]) + sleb128(parse_int(expr[1])) + bytes([0x0B])
        if op == "i64.const":
            return bytes([0x42]) + sleb128(parse_int(expr[1])) + bytes([0x0B])
        if op == "f64.const":
            return bytes([0x44]) + struct.pack("<d", parse_float(expr[1])) + bytes([0x0B])
        raise SyntaxError(f"Unsupported const expr op: {op}")

    # Compile each function body
    compiled_bodies: list[bytes] = []
    for f in funcs:
        local_map: dict[str, int] = {}
        for idx, (lname, _) in enumerate(f["params"]):
            if lname:
                local_map[lname] = idx
        base = len(f["params"])
        for idx, (lname, _) in enumerate(f["locals"]):
            if lname:
                local_map[lname] = base + idx

        code = bytearray()
        label_stack: list[str | None] = []

        def resolve_local(ref: str) -> int:
            return local_map[ref] if ref.startswith("$") else parse_int(ref)

        def resolve_global(ref: str) -> int:
            return global_names[ref] if ref.startswith("$") else parse_int(ref)

        def resolve_func(ref: str) -> int:
            return func_names[ref] if ref.startswith("$") else parse_int(ref)

        def resolve_label(ref: str) -> int:
            if not ref.startswith("$"):
                return parse_int(ref)
            for depth, lbl in enumerate(reversed(label_stack)):
                if lbl == ref:
                    return depth
            raise KeyError(f"Unknown label {ref} in func {f['name']}")

        def parse_block_args(args: list[Any]) -> tuple[str | None, int, int]:
            pos = 0
            lbl = None
            if pos < len(args) and is_var_ref(args[pos]) and args[pos].startswith("$"):
                lbl = args[pos]
                pos += 1
            btype = 0x40
            if pos < len(args) and isinstance(args[pos], list) and args[pos][0] == "result":
                btype = VAL_TYPES[args[pos][1]]
                pos += 1
            return lbl, btype, pos

        def emit_expr(expr: Any) -> None:
            if not isinstance(expr, list) or not expr:
                raise SyntaxError(f"Expected instruction S-expression, got {expr}")
            op = expr[0]
            args = expr[1:]

            if op in ("block", "loop"):
                lbl, btype, pos = parse_block_args(args)
                code.append(0x02 if op == "block" else 0x03)
                code.append(btype)
                label_stack.append(lbl)
                for sub in args[pos:]:
                    emit_expr(sub)
                label_stack.pop()
                code.append(0x0B)
                return

            if op == "if":
                lbl, btype, pos = parse_block_args(args)
                # Separate optional folded condition expressions before (then ...)
                then_idx = None
                for k in range(pos, len(args)):
                    if isinstance(args[k], list) and args[k] and args[k][0] == "then":
                        then_idx = k
                        break
                if then_idx is None:
                    raise SyntaxError(f"(if ...) missing (then ...) in {f['name']}")
                for cond_expr in args[pos:then_idx]:
                    emit_expr(cond_expr)
                code.append(0x04)
                code.append(btype)
                label_stack.append(lbl)
                for sub in args[then_idx][1:]:
                    emit_expr(sub)
                if then_idx + 1 < len(args):
                    else_form = args[then_idx + 1]
                    if not (isinstance(else_form, list) and else_form and else_form[0] == "else"):
                        raise SyntaxError(f"Expected (else ...) after (then ...) in {f['name']}")
                    code.append(0x05)
                    for sub in else_form[1:]:
                        emit_expr(sub)
                    if then_idx + 2 < len(args):
                        raise SyntaxError("Extra items after (else ...)")
                label_stack.pop()
                code.append(0x0B)
                return

            # In folded WAT, trailing nested S-expressions are operands evaluated before op
            operand_exprs: list[Any] = []
            imm_args: list[str] = []
            for a in args:
                if isinstance(a, list):
                    operand_exprs.append(a)
                else:
                    imm_args.append(a)

            for sub in operand_exprs:
                emit_expr(sub)

            if op in SIMPLE_OPS:
                code.extend(SIMPLE_OPS[op])
            elif op == "i32.const":
                code.append(0x41)
                code.extend(sleb128(parse_int(imm_args[0])))
            elif op == "i64.const":
                code.append(0x42)
                code.extend(sleb128(parse_int(imm_args[0])))
            elif op == "f64.const":
                code.append(0x44)
                code.extend(struct.pack("<d", parse_float(imm_args[0])))
            elif op == "local.get":
                code.append(0x20)
                code.extend(uleb128(resolve_local(imm_args[0])))
            elif op == "local.set":
                code.append(0x21)
                code.extend(uleb128(resolve_local(imm_args[0])))
            elif op == "local.tee":
                code.append(0x22)
                code.extend(uleb128(resolve_local(imm_args[0])))
            elif op == "global.get":
                code.append(0x23)
                code.extend(uleb128(resolve_global(imm_args[0])))
            elif op == "global.set":
                code.append(0x24)
                code.extend(uleb128(resolve_global(imm_args[0])))
            elif op == "br":
                code.append(0x0C)
                code.extend(uleb128(resolve_label(imm_args[0])))
            elif op == "br_if":
                code.append(0x0D)
                code.extend(uleb128(resolve_label(imm_args[0])))
            elif op == "call":
                code.append(0x10)
                code.extend(uleb128(resolve_func(imm_args[0])))
            elif op in MEM_OPS:
                opcode, nat_align = MEM_OPS[op]
                offset = 0
                align_bytes = nat_align
                for imm in imm_args:
                    if imm.startswith("offset="):
                        offset = parse_int(imm.split("=", 1)[1])
                    elif imm.startswith("align="):
                        align_bytes = parse_int(imm.split("=", 1)[1])
                    else:
                        raise SyntaxError(f"Unknown memarg {imm}")
                if align_bytes <= 0 or (align_bytes & (align_bytes - 1)) != 0 or align_bytes > nat_align:
                    raise ValueError(f"Invalid alignment {align_bytes} for {op}")
                code.append(opcode)
                code.extend(uleb128(int(math.log2(align_bytes))))
                code.extend(uleb128(offset))
            else:
                raise SyntaxError(f"Unsupported WAT instruction '{op}' in {f['name']}")

        for stmt in f["body"]:
            emit_expr(stmt)
        code.append(0x0B)  # end of func

        # Compress consecutive locals of same type into runs
        local_runs: list[bytes] = []
        if f["locals"]:
            cur_type = f["locals"][0][1]
            cur_count = 0
            for _, lt in f["locals"]:
                if lt == cur_type:
                    cur_count += 1
                else:
                    local_runs.append(uleb128(cur_count) + bytes([VAL_TYPES[cur_type]]))
                    cur_type = lt
                    cur_count = 1
            local_runs.append(uleb128(cur_count) + bytes([VAL_TYPES[cur_type]]))

        body_bytes = encode_vec(local_runs) + bytes(code)
        compiled_bodies.append(uleb128(len(body_bytes)) + body_bytes)

    # Assemble W3C WASM binary
    out = bytearray(b"\x00asm\x01\x00\x00\x00")

    # 1. Type section
    if types_list:
        t_items = []
        for p_types, r_types in types_list:
            t_items.append(
                bytes([0x60])
                + encode_vec([bytes([VAL_TYPES[t]]) for t in p_types])
                + encode_vec([bytes([VAL_TYPES[t]]) for t in r_types])
            )
        out.extend(encode_section(1, encode_vec(t_items)))

    # 3. Function section
    if func_type_indices:
        out.extend(encode_section(3, encode_vec([uleb128(ti) for ti in func_type_indices])))

    # 5. Memory section
    if memories:
        m_items = []
        for min_p, max_p in memories:
            if max_p is None:
                m_items.append(bytes([0x00]) + uleb128(min_p))
            else:
                m_items.append(bytes([0x01]) + uleb128(min_p) + uleb128(max_p))
        out.extend(encode_section(5, encode_vec(m_items)))

    # 6. Global section
    if globals_list:
        g_items = [
            bytes([VAL_TYPES[g["type"]], g["mut"]]) + compile_const_expr(g["init"])
            for g in globals_list
        ]
        out.extend(encode_section(6, encode_vec(g_items)))

    # 7. Export section
    if exports:
        e_items = [encode_str(name) + bytes([kind]) + uleb128(idx) for name, kind, idx in exports]
        out.extend(encode_section(7, encode_vec(e_items)))

    # 10. Code section
    if compiled_bodies:
        out.extend(encode_section(10, encode_vec(compiled_bodies)))

    # 11. Data section
    if data_segments:
        d_items = [
            bytes([0x00, 0x41]) + sleb128(off) + bytes([0x0B]) + uleb128(len(raw)) + raw
            for off, raw in data_segments
        ]
        out.extend(encode_section(11, encode_vec(d_items)))

    return bytes(out)


def main() -> int:
    if len(sys.argv) != 3:
        print(f"Usage: {sys.argv[0]} <input.wat> <output.wasm>", file=sys.stderr)
        return 2
    in_path = Path(sys.argv[1])
    out_path = Path(sys.argv[2])
    wasm_bytes = compile_wat(in_path.read_text(encoding="utf-8"))
    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_bytes(wasm_bytes)
    print(f"Compiled {in_path} -> {out_path} ({len(wasm_bytes)} bytes)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

