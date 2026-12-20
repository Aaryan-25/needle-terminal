# The outside pieces

## What this list is

Everything Needle uses that someone else made: what each piece is for, and whether it's inside this folder or has to come from your system. This is the list to put on your map, and to replace one by one if you ever want your own.

## Inside this folder (nothing to install)

| Piece | What it does | Where |
|---|---|---|
| Lua 5.4.7 | the language Needle itself and its extensions are written in | `vendor/lua` |
| stb_truetype | turns a font file into letters | `vendor/stb_truetype.h` |
| stb_image | reads pictures (PNG, JPG, BMP, GIF …) | `vendor/stb_image.h` |

## From your system, to build and run Needle

| Piece | What it does | Needed? |
|---|---|---|
| a C compiler, make, pkg-config | build it | to build |
| **SDL3** | the window, keys, the mouse, the clipboard | yes |
| **OpenGL ES 3** (Mesa, or your graphics driver) | the glass: GPU shaders like the CRT | for the glass only: without it, Needle draws plain |
| the C library (libc, libm, libdl) | the basics every C program uses | yes (always there) |
| a font: your system's monospace font, or any TTF at `fonts/needle.ttf` (or the `look.font` setting) | the letters | yes |
| **HarfBuzz** | joins letters the way Hindi, Arabic and others need (the **languages** extension) | optional: `make` uses it when it's there |
| cmake and git | to build SDL3 from its source, where your system has no SDL3 package | sometimes |

## From your system, for some extensions

| Piece | Used by | What for |
|---|---|---|
| **bubblewrap** (bwrap) | bridge | the wall around program extensions |
| **Python 3** | lsp, netsurf, your Python extensions | they're Python programs |
| git | manager | installing an extension from a Git link |
| a shell (sh, bash …) | terminal | the terminal runs your shell |
| pyright, clangd, lua-language-server, gopls, rust-analyzer, typescript-language-server … | lsp | errors, hover, completion: whichever are installed |
| clang-format, black, stylua, shfmt, prettier … | format | tidying code: whichever are installed |
| git, cmake, a C++ compiler, curl, fontconfig (fc-match) | litehtml | building it (its `run.sh` fetches litehtml itself, at a fixed version) and fetching pages |
| litehtml (fetched by its `run.sh`) | litehtml | laying out HTML and CSS |
| NetSurf (its framebuffer version) | netsurf | the browser itself |
| curl | litehtml, netsurf | fetching pages (every connection shown in the journal) |
| pdftoppm (poppler) | media | PDFs, page by page |
| pandoc | media | Word and ODT documents as text |
| xdg-open | media | audio and video, in your own player |
| whatever runs your code (python3, a C compiler …) | live | running the program on your page |
| Mask (`mask`), Guix | map | what a file is, and its source |

An extension whose piece is missing waits or says so: its INFO in Ctrl+, shows what it needs.
