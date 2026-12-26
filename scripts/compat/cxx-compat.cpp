// **The one symbol Apple's older macOS does not have.**
//
// **What the problem is.** The engine is compiled with a libc++ that is not
// Apple's own — the package is built on a Linux machine with zig, and zig
// carries LLVM's libc++ headers ⇒ ⇒ ⇒ and those headers ask the question
// "does the runtime have this symbol?" ⇒ ⇒ ⇒ and a libc++ that knows
// nothing about Apple's runtimes says yes ⇒ ⇒ ⇒ so the header names the
// symbol in the dylib instead of inlining it ⇒ ⇒ ⇒ and the engine's
// archive asks for `std::__1::__hash_memory` ⇒ ⇒ ⇒.
//
// **And macOS 15 does not have it.** libc++ grew that symbol in LLVM 21,
// and Apple's runtime got it in macOS 26 ⇒ ⇒ ⇒ so a program that links
// this package and runs on macOS 15 dies before its first line:
// "Symbol not found: __ZNSt3__113__hash_memoryEPKvm" ⇒ ⇒ ⇒.
//
// **What this file is.** The symbol, with the algorithm libc++ itself uses
// ⇒ ⇒ ⇒ so a program on macOS 26 hashes what the runtime's own copy
// would have hashed ⇒ ⇒ ⇒ and nothing else changes.
//
// **The name.** Apple's linker puts an underscore in front of a C++ name,
// so the name in the object file has two: `__ZNSt3__…` ⇒ ⇒ ⇒ and that is
// the name the engine asks for ⇒ ⇒ ⇒.
//
// **The size.** A few kilobytes — the hash is inlined, and the object is
// stripped before it goes into the package.
//
// **The definition is weak** ⇒ ⇒ ⇒ and that is not a detail: a program that
// links a C++ runtime of its own (the toolchain's own libc++, statically)
// has that symbol too ⇒ ⇒ ⇒ and two strong definitions of one symbol are a
// link error ⇒ ⇒ ⇒ while a weak one steps aside for the strong one ⇒ ⇒ ⇒.
// The weak definition is used when nothing else has the symbol ⇒ ⇒ ⇒ which
// is the case that matters: macOS 15's runtime does not have it.

#include <cstddef>
#include <functional>

// **The name the engine asks for** — the mangled one, so the linker is not
// told which namespace it lives in.
extern "C" __attribute__((weak)) std::size_t duckdbx_hash_memory(const void*, std::size_t)
    __asm__("__ZNSt3__113__hash_memoryEPKvm");

extern "C" __attribute__((weak)) std::size_t duckdbx_hash_memory(const void* data,
                                                                  std::size_t size) {
    // **libc++'s own hash** — the same one the runtime's copy computes.
    return std::__1::__murmur2_or_cityhash<std::size_t>()(data, size);
}
