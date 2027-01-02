# Independent review candidate: strict, display-only OCR cache

Not deployed. No live game, capture, WinRT OCR, account or network exercised.
The exact original PR #3 (f560f637…) could skip a localized high-contrast
16×24 synthetic block, a 75% pixel change between sampled columns, full-band
0→31 intensity change and malformed/truncated buffer. Its actual pure
merge accepted HP 10/gold 0 after one erroneous fresh read and two cached
copies, falsely satisfying three-read confirmation.

The candidate only skips byte-identical BGR pixels of complete bands (stride
padding alone is excluded). Every region and vertical slice must succeed;
fallback reinitializes the composite, flushes GDI before inspecting pixels,
and errors invalidate instead of caching. Complete identity includes HWND,
PID, dimensions and an explicit overlay/session generation. Dataset patch,
set and exact sorted champion roster changes invalidate the parsed cache.
Observed focus loss, reset, capture/OCR failure and pending confirmations
force fresh OCR. A reused result is marked cached and cannot advance HP/gold
confirmation, stage regression/reset, shop merge or augment-wait decisions.
Reset/open-window events remain independently handled.

The pure gate retains at most one signature set, ≤8 MiB across ≤16 bands;
all geometry and length checks are overflow-safe and counters saturate.
The production 960×140×5×3 BGR signature is 2,016,000 bytes (one saved and
one current set, plus temporary value copies); extended captures do not
generate signatures. OCR cache needs complete parsed fields and bounded
raw text (≤256 lines, ≤64 KiB), otherwise no reuse. Logical generation changes
invalidate even at the same resolution. HWND/PID reuse between unobserved
events is not an independently verified OS lifetime identity; exact pixels
and display-only semantics limit stale evidence.

A maximum of eight consecutive cached scans forces fresh OCR; this is a
count bound, not a guaranteed elapsed time. Static synthetic scenario still
skips 89 of 100 scans after initial registration. Brightness and animation
changes now force OCR; this deliberately prioritizes correctness, and the
real skip rate/CPU/latency/memory on Windows is unmeasured. No native Windows
build or actual capture/OCR is claimed (Windows-target Nim semantic checks
only; pure tests executed on Linux).

## Subsequent isolated native Windows verification

Nim 2.4.2 amd64, GCC 16.2.0 MinGW-W64; the source archive SHA-256
`1ab0a8752ea45fa06f14b34093a0e14e5e3f4c2f6723f5c7e9ee8165eb64620c`
was checked, plus all 29 source, config and test files before and after.
All eight pure test compile/run combinations passed: delta 15/15 and OCR/state
168/168 in debug and release, independent delta and merge tests exit 0 in
both. Full Windows app release compiled, size 2,431,162 bytes, SHA-256
`42cca17d0896593b9cb8cccf814e1a8a17d00cab8d68bc424d48060c3b889557`.
The binary was **never executed**; no live capture, OCR, game or account
activity, no native Windows performance claim, and no change to the user's
working checkout. Native verification used 2.4.2; Linux pure tests and
Windows-target semantic checks used Nim 2.4.4.
