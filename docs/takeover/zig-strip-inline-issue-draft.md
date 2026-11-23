# Draft issue for the Zig project (not posted)

**Title:** LLVM backend segfaults when a stripped module inlines an `inline fn` from an unstripped module

### Zig version

0.17.1 (official release binary), host aarch64-macos.

### Steps to reproduce

`a.zig`

```zig
pub inline fn g(x: u32) u32 {
    return x;
}
```

`b.zig`

```zig
const a = @import("a");
test {
    _ = a.g(1);
}
```

```
zig test --test-no-exec -fstrip --dep a -Mroot=b.zig -fno-strip -Ma=a.zig
```

### Observed

The compiler prints nothing and exits 139 (SIGSEGV); occasionally 138 (SIGBUS).

### Expected

The test binary is compiled, as it is in each of these, which all exit 0:

```
zig test --test-no-exec -fstrip    --dep a -Mroot=b.zig -fstrip    -Ma=a.zig   # both stripped
zig test --test-no-exec            --dep a -Mroot=b.zig            -Ma=a.zig   # neither flag
zig test --test-no-exec -fno-strip --dep a -Mroot=b.zig -fstrip    -Ma=a.zig   # the reverse
```

### What it depends on

- The calling module is compiled with strip and the module that holds the inlined function is not. The reverse compiles; both the same compiles.
- The inlined body has a named parameter or a local. An `inline fn` with neither compiles, and so does a plain `fn` called normally. A call made with `.always_inline` crashes the same way.
- The LLVM backend. The self-hosted backend and `-ofmt=c` compile. `-fno-emit-bin -femit-llvm-ir` still crashes.
- Not `zig test`: with `b.zig` as

  ```zig
  const a = @import("a");
  export fn f(x: u32) u32 {
      return a.g(x);
  }
  ```

  `zig build-obj -fstrip --dep a -Mroot=b.zig -fno-strip -Ma=a.zig` also exits 139.
- Not the target, `-mcpu`, or the optimize mode: Debug, ReleaseSafe and ReleaseFast crash for every target tried with `-fllvm`. ReleaseSmall strips by default, so it compiles unless the inlined module is given `-fno-strip`.

### How it is met in practice

A module with no strip setting of its own takes that of the first module to list it, and `std` follows the root. So a test whose root is not stripped, importing a stripped module that calls any `inline fn` of `std` (for example `std.mem.readInt`), crashes the compiler with no message.

### Notes

No symbolised stack: the release binary has no symbols for its Zig code. From the system's crash report, a worker thread reads a byte at a wild address after indexing a table with a handle of `0x3FFFFFFF`.
