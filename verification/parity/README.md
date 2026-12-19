# Browser parity decisions

The linked daemon delegates the choice between clipping, restored visibility,
missing controls and measurement comparison to the parity crate. Swift supplies
unambiguous matched DOM samples, computes spreads, parses CSS and formats hints.

Run the following commands from the repository root on the verification host.

```sh
out=$(mktemp -d)
bash verification/parity/prove.sh "$RATTLE_SOURCE" "$out/model"
cargo build --manifest-path core/Cargo.toml --release --frozen -p faber-parity
python3 verification/parity/check.py --model "$out/model" --rust core/target/release/faber-parity
```

The CLI accepts `--json` and whitespace-separated rows of eight integers.
The first six flags are history mode, previously clipped, currently clipped,
missing, control and same tag. The next integer selects geometry difference
(0), style difference (1) or scroll alignment (2). The final unsigned integer
is the binary64 bit pattern of a nonnegative absolute delta, excluding NaN.
The result contains a hint code (0 none, 1 clipped, 2 restored, 3 absent,
4 compare) and a metric decision (0 false, 1 true).

The hint and metric functions have ten postconditions on integer inputs. The metric
proof uses ordered nonnegative binary64 encodings. It makes no claim about CSS
parsing, floating-point subtraction or conversion to those inputs. The differential
runner exercises all 64 flag combinations at seven values per metric, including
the adjacent encodings on either side of each threshold.

Extended rows append 22 integers to the original eight. Four groups use the
argument order in the C header for web, cell, column and refresh. Their four
result codes follow the two original results. The verification model includes
15 further postconditions, and the runner exercises every combination within
each group. The contracts cover session admission and publication, compensation
after failed matrix inspection, viewport choice, reuse and retry of individual
browser columns and suppression of captures for pinned boards. The host owns
session identity, transport effects, persistence and delivery of observations.
