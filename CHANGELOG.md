# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- Library API (`src/inimlib.nim`) for embedding INim programmatically
- JSON-RPC server (`src/inimrpc.nim`) for external tool integration

## [1.0.0] - 2024-06-28

### Changed

- Nim 2.0 compatibility
- Unit tests and lint fixes
- Updated dependencies (cligen, noise)

### Fixed

- Threadpool warnings
- Config directory compile-time determination
- getTempDir usage for newer Nim versions
- Broken `--withTools` flag

## [0.6.1] - 2020-10-05

### Fixed

- Nimble package error
- Echo runtime output

### Changed

- Bumped cligen version
- Removed deprecated calls
- Pinned noise commit for Ctrl-X support

## [0.6.0] - 2020-09-06

### Added

- Pipe code to INim for execution and exit
- Ctrl-X to open code in `$EDITOR`
- Extra built-in commands
- Devel branch CI

### Fixed

- Flags without `-d` prefix
- Block ending in echo
- showColor regression
- Unable to unindent (#93)
- Error type printing

## [0.5.0] - 2020-06-07

### Added

- Integration tests
- Option to disable automatic indentation
- Version string from Nimble package info

### Fixed

- Create .config directory if not present

## [0.4.7] - 2020-05-09

### Fixed

- Minor bug fixes

## [0.4.2] - 2019-05-23

### Added

- Help menu
- Printing without using echo
- Startup symbol definitions
- RootObj trigger for indent
- Quit with Ctrl+D

### Fixed

- Nimble test compatibility
- Nim 0.19.0 compilation

## [0.4.1] - 2018-08-04

### Fixed

- Windows: removed unicode char from welcome screen
- Windows: nimble package warning
- Windows: discard shortcut

## [0.4.0] - 2018-08-04

### Added

- Ctrl-C breaks current expression instead of exiting
- Discard shortcut for complex expressions (e.g., `fmt"{var}"`)
- Preload code with `-s` argument
- Display stack trace for errors with `--srcFile`

### Changed

- Removed `import terminal` from REPL session for faster compile times
- Discard shortcut type colorized to yellow

### Fixed

- Error handling while indented
- Runtime error messages (show only relevant line)
- Discarded errors from imported modules

[Unreleased]: https://github.com/inim-repl/INim/compare/v1.0.0...HEAD
[1.0.0]: https://github.com/inim-repl/INim/compare/v0.6.1...v1.0.0
[0.6.1]: https://github.com/inim-repl/INim/compare/v0.6.0...v0.6.1
[0.6.0]: https://github.com/inim-repl/INim/compare/v0.5.0...v0.6.0
[0.5.0]: https://github.com/inim-repl/INim/compare/v0.4.7...v0.5.0
[0.4.7]: https://github.com/inim-repl/INim/compare/0.4.2...v0.4.7
[0.4.2]: https://github.com/inim-repl/INim/compare/0.4.1...0.4.2
[0.4.1]: https://github.com/inim-repl/INim/compare/0.4.0...0.4.1
[0.4.0]: https://github.com/inim-repl/INim/releases/tag/0.4.0
