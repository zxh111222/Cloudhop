# 开发与测试

在个人分支中保留上游 MIT 声明。日常测试使用模拟屏幕、模拟后端和回环连接。

- Mac 的构建和版本检查见[项目首页](README.md)。只测试底层 C 可运行 `make test-pixels`。
- [功能对照](docs/PARITY.md)和[性能复测](docs/PERFORMANCE.md)记录基线。
- 发布前检查实际仓库归属、更新公钥、原生系统权限与平台签名。

Thanks for helping. A few rules keep this project safe to run on people's machines.

## Setup

```bash
uv venv --python 3.12 .venv
uv pip install --python .venv/bin/python -e ".[dev]"
.venv/bin/python -m pytest
```

### Windows development

From the checkout in PowerShell:

```powershell
py -3.12 -m venv .venv
.\.venv\Scripts\python.exe -m pip install -e ".[dev]"
.\.venv\Scripts\python.exe -m pytest
```

Keep Win32 calls behind platform checks. Test event encoding with a fake dispatcher, use synthetic frames, and bind local test servers to loopback only. The Swift app builds on macOS only.

## The merge gate: `make ci`

Run `make ci` for the full local checks. CI runs the same targets, one job per
part, on every pull request (macOS and Linux; Windows runs the same pytest and
cargo commands). It stops at the first problem:

| Part | Target | What it checks |
| --- | --- | --- |
| Lint | `make ci-lint` | `ruff check`, `ruff format --check`, `cargo fmt --check`; mypy prints its error count (report only for now) |
| Schema | `make ci-schema` | the protocol schema is valid, its examples validate, the brain's frames match it |
| Python | `make ci-python` | every test, with line coverage at or above the floor in the Makefile (macOS) |
| Rust | `make ci-rust` | `cargo clippy -D warnings` (also for the Windows backends), every client test |
| Swift | `make ci-swift` | SkyPixels sanitizers, Swift build and test suites (macOS only) |
| Security | `make ci-security` | gitleaks on the full history; pip-audit on every pin and lock; cargo-deny (advisories, licenses, crates.io only); actionlint, zizmor and the workflow policy; the leak scan |

`make fmt` formats Python and Rust and applies the safe lint fixes. The tools
are pinned and checksum-verified into `.tools/` by `scripts/ci/tools.sh`
(`make tools`); Rust is the pinned toolchain from rustup (`rustup toolchain
install 1.98.1 --component clippy,rustfmt` and `rustup target add
x86_64-pc-windows-msvc --toolchain 1.98.1`).

Run `make tools` to install the full set. Individual CI targets install only
their required binaries and share the same pinned Python tools environment
when needed. The standalone `make ci-leaks` and `make ci-conflicts` scans
use an existing project interpreter or Python 3.11+ on the path.
`make ci-workflows` checks the tool selection. To run just that check
offline, use `sh scripts/ci/test_tools.sh`.

Workflow policy (checked by `make ci-workflows`): no `pull_request_target`,
every action pinned by full commit SHA, a read-only token by default, a
timeout on every job, no `continue-on-error`. A test that cannot pass on
Windows yet is skipped by name in `tests/conftest.py` with its reason and
issue, never the whole job.

A test that runs over 2 minutes stops pytest with every thread's traceback
(`tests/hang_guard.py`), so a hang fails its job fast instead of at the job's
time limit. A test that needs longer says so with
`@pytest.mark.timeout_s(seconds)`; `SKYDIVE_TEST_TIMEOUT_S=0` turns the limit
off for a debugger. Coverage (`make ci-python`) makes tests slower and CI
runners are slower still, so mark any test that takes over 40 s under
`make ci-python` (`--durations=40` lists them). On Windows each asyncio event loop opens
two loopback TCP ports, which stay taken for minutes after the loop closes:
in a test that makes many calls, share one loop (`asyncio.Runner`, as in
`tests/test_gate_always_ask.py`) rather than an `asyncio.run` per call.
`tests/conftest.py` also makes those ports close at once on Windows
(`tests/loopback_pairs.py`).


## Rules

1. **Tests stay offline.** No network, no real screen injection. Use `providers/fake.py`, `decide/fake.py`, `httpx.MockTransport` and synthetic frames.
2. **Dry-run stays the CLI default.** Anything that injects input must go through `act/executor.py`, the safety gate and the kill switch.
3. **No vendor SDKs.** Provider adapters use httpx directly and follow `providers/base.py` (`create(model, config)`, set `self.timing`, never put keys in errors).
4. **Keep telemetry local.** Local JSONL only.
5. **Pin exact versions** for any new dependency and explain why it is needed.
6. **No secrets in code, tests, fixtures or git history.**

## Adding a provider

1. Add `src/skydive/providers/<vendor>.py` with `create(model, config) -> Provider`.
2. Register the vendor alias in `providers/__init__.py` (`VENDORS`).
3. Add a key env var default in `config.py` (`DEFAULT_KEY_ENVS`) and a base URL if needed.
4. Add a mocked streaming test in `tests/test_providers.py`.

## Adding a decider

Implement `decide/base.py`'s `Decider` protocol in `decide/<name>.py` with `create(spec_rest, config)`, register it in `decide/__init__.py`, and test it with a mocked transport.

## Windows and Linux clients

The Windows and Linux clients are Rust, in `clients/` (shared core plus one
crate per OS); every test runs on any OS with fake backends:
`make test-clients`. The wire protocol is `protocol/skydive-protocol.v1.json`;
change it first, then the brain and the clients (`make test-protocol`). Layout,
technology choice and the first tasks per OS: `clients/MONOREPO.md`.

## Style

Python 3.11+, type hints, small modules, plain docstrings that say why. Run `make ci` before sending a change.
