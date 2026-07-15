<img width="600" height="337" alt="ezgif-5f6e83e294ee0845" src="https://github.com/user-attachments/assets/60828954-fffa-4bba-b9ea-7ecb28b289d7" />


# claudeshifter (clauch)

> Because typing `/model claude-opus-4-6` is for people who don't own a racing shifter.

**clauch** turns a physical USB gear shifter into a Claude model selector. Slam it into first gear for cheap and fast. Yank it all the way to sixth for the big brain stuff. Throw it in reverse to nuke your context. It's ridiculous. It's perfect.

```
Gear 1 → Haiku    (low effort)    · quick & cheap
Gear 2 → Sonnet   (low effort)    · light tasks
Gear 3 → Sonnet   (medium effort) · everyday
Gear 4 → Sonnet   (high effort)   · when it matters
Gear 5 → Opus     (medium effort) · reasoning
Gear 6 → Opus     (high effort)   · deep thinking
Gear 7 → Opus     (max effort)    · pulling out the big guns
Gear R → /clear                   · nuke it from orbit
```

---

## How it works

1. Your shifter is a USB HID device
2. A small Rust NIF ([rustler](https://github.com/rusterlium/rustler) + [hidapi](https://crates.io/crates/hidapi)) reads HID reports from it
3. An Elixir app decodes the gear position and debounces it
4. The right `/model` and `/effort` slash commands get sent to your tmux Claude session
5. You feel like a race car driver, but for AI prompts

---

## Requirements

- macOS (Linux probably works if you're brave)
- A USB gear shifter (tested with Thrustmaster TH8A, vendor `0x044F`, product `0xB660`)
- [Elixir](https://elixir-lang.org/install.html) 1.14+
- [Rust](https://rustup.rs) (build-time only — compiles the HID reader NIF; hidapi is bundled, no system library needed)
- `tmux` running a Claude session

```bash
brew install tmux
```

---

## Installation

### Homebrew (recommended)

```bash
brew tap chapai/claudeshifter
brew trust --formula chapai/claudeshifter/clauch
brew install clauch
```

`brew trust` clears the third-party tap-trust prompt for just this formula — Homebrew requires it before running formulae from taps outside `homebrew/core`. This installs the `clauch` binary (and its `hid_reader` NIF) along with `erlang`. Then jump to [Configure](#2-configure).

To upgrade later:

```bash
brew update && brew upgrade clauch
```

### From source

#### 1. Clone & build

```bash
git clone <this-repo>
cd claudeshifter

mix deps.get
mix escript.build
```

This produces a `clauch` binary in the project root. Copy it somewhere on your `$PATH` if you want:

```bash
cp clauch /usr/local/bin/clauch
```

#### 2. Configure

Copy and edit the config:

```bash
cp config.yaml my-config.yaml
```

At minimum, set your device IDs and tmux target:

```yaml
device:
  vendorId: "0x044F"    # find yours with: hidapi-hidtest or system_profiler SPUSBDataType
  productId: "0xB660"

tmuxTarget: claude      # name of your tmux session running Claude
```

Map your gears however you want:

```yaml
gears:
  "1":
    model: haiku
    effort: low
    label: "1st  · quick & cheap"
  "7":
    model: claude-opus-4-6   # full model IDs work too
    effort: max
    label: "7th  · we're going for it"
  "8":
    commands: ["/clear"]     # raw slash commands instead of model/effort
    label: "R    · scorched earth"
```

Config is discovered in this order:
1. `$CLAUCH_CONFIG` env var
2. Same directory as the `clauch` binary
3. Current working directory

#### 3. Run

Start a tmux session with Claude if you don't have one:

```bash
tmux new -s claude 'claude'
```

Then, in another terminal:

```bash
./clauch
```

Shift gears. Watch models change. Feel powerful.

---

## Finding your device IDs

On macOS:

```bash
system_profiler SPUSBDataType | grep -A5 "Vendor ID\|Product ID"
```

Or plug in the shifter and look for something that sounds like a game controller. The vendor/product IDs are hex values like `0x044F`.

---

## Troubleshooting

**`clauch` can't find the `hid_reader` NIF** — make sure you built with `mix escript.build` and that `priv/hid_reader.so` exists next to the binary.

**Nothing happens when I shift** — check `tmuxTarget` in your config matches your actual tmux session name (`tmux ls` to list them).

**Permission denied on the HID device** — on macOS you may need to run with `sudo` the first time or configure USB device permissions.

**Wrong gear detected** — adjust `debounceMs` in your config if gear changes feel jumpy or laggy.

**Shifter not plugged in yet** — that's fine, `clauch` will print `waiting for shifter…` and keep polling until it shows up. Unplugging it later prints `shifter disconnected, waiting for reconnect…` and picks back up automatically once it's plugged back in — no restart needed.

---

## Building from source

```bash
mix deps.get       # fetch Elixir deps
mix compile        # compile Elixir + build the Rust HID reader NIF (needs cargo)
mix escript.build  # bundle everything into the ./clauch binary
```

---

## License

[WTFPL](LICENSE) — Do What The Fuck You Want To Public License. If you're buying a racing shifter specifically to change Claude models faster, you're already beyond saving.
