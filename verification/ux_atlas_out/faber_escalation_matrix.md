# Faber Minimal Escalation Matrix (`escalation_router`)

Exhaustively collapsed from **384** compiled Rattle/AnTT binary evaluations (`verdict_conf × blast_radius × host_opt_in × retry_count × resource_pressure × pin_ambiguity`), proving:
- **Zero silent host-desktop hijacks** (`silent_host_hijacks = 0`)
- **Strictly bounded agent retries** (`retry_count < 2`, `unbounded_retries = 0`)
- **Minimal human interruptions** (`unnecessary_interruptions = 0`)

## Exhaustive Decision Distribution (384 combinations)

| Decision | Combinations | Share | Mode |
|---|---:|---:|---|
| `AutoProceed` | 20 | 5.2% | Agent-auto |
| `AutoRetry` | 20 | 5.2% | Agent-auto (bounded ≤2) |
| `AskHuman` | 128 | 33.3% | Human-gate |
| `HardBlock` | 216 | 56.2% | Recovery / Remediation |

## Collapsed Minimal Truth Table (Priority-Ordered Prime Rules)

`*` = don't-care (value does not change the decision).

| Priority | `blast_radius` | `host_opt_in` | `resource_pressure` | `pin_ambiguity` | `verdict_conf` | `retry_count` | Decision | Reason / Remediation |
|---:|---|---|---|---|---|---|---|---|
| 1 | `HostDesktop` | `0 (No)` | `*` | `*` | `*` | `*` | **`HardBlock`** | `HostDesktopDenied`: pass `--allow-host-window` or run in isolated VM |
| 2 | `!= HostDesktop` or `opt_in=1` | `*` | `1 (High)` | `*` | `*` | `*` | **`HardBlock`** | `ResourcePressureHardStop`: reclaim VM memory/slots before retry |
| 3 | `ExternalIrreversible` | `*` | `0` | `*` | `*` | `*` | **`AskHuman`** | `ExternalIrreversibleGate`: explicit human approval (`git push`/release) |
| 4 | `IsolatedVM \| LocalWorkspace \| Host(opt_in)` | `1 if Host` | `0` | `1 (Ambiguous)` | `*` | `*` | **`AskHuman`** | `PinAmbiguity`: human disambiguates target pin |
| 5 | `IsolatedVM \| LocalWorkspace \| Host(opt_in)` | `1 if Host` | `0` | `0 (Clear)` | `2 (High)` | `*` | **`AutoProceed`** | Autonomous — zero human interruption |
| 6 | `IsolatedVM \| LocalWorkspace \| Host(opt_in)` | `1 if Host` | `0` | `0 (Clear)` | `0 \| 1` | `< 2` | **`AutoRetry`** | Autonomous bounded retry (`retry_count + 1`) |
| 7 | `IsolatedVM \| LocalWorkspace \| Host(opt_in)` | `1 if Host` | `0` | `0 (Clear)` | `1 (Borderline)` | `≥ 2` | **`AskHuman`** | `BorderlineConfidence`: retries exhausted, human reviews verdict |
| 8 | `IsolatedVM \| LocalWorkspace \| Host(opt_in)` | `1 if Host` | `0` | `0 (Clear)` | `0 (Low/Fail)` | `≥ 2` | **`AskHuman`** | `RetryBudgetExhausted`: retries exhausted, human intervenes |

## Key Takeaway for Caesar
The human is **never** interrupted for high-confidence isolated VM, local workspace, or explicitly opted-in host work with normal resource pressure and clear pins. The human is interrupted **only** for: (a) irreversible external gates, (b) ambiguous pins, or (c) exhausted retry budgets (`retry_count ≥ 2`). Host-desktop hijacks without opt-in and high resource pressure are **HardBlocked** deterministically before touching the desktop.
