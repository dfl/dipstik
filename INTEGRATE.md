# Integrating dipstik into Your Project

Copy `dipstik.jl` to your project's test directory.

## For Humans: Add to CLAUDE.md

```markdown
## Audio Validation (dipstik)

The project includes `test/dipstik.jl` for audio validation.

### Quick Commands

\`\`\`bash
# Render and validate (pipeline, no temp files)
./render | julia test/dipstik.jl - --f32 --freqs=FREQ1,FREQ2 --strict

# Compare to golden reference
./render | julia test/dipstik.jl - --f32 --reference=test/golden.wav

# Test bypass/mute path
./render --bypass | julia test/dipstik.jl - --f32 --expect-silence
\`\`\`

### Exit Codes
- 0 = PASS
- 1 = FAIL

See the dipstik README for full documentation.
```

## For Agents: Add AGENT_PROMPT.md

Copy `AGENT_PROMPT.md` alongside the tool. This tells agents **how to reason** about audio issues, not just how to invoke the tool.

Key difference:
- `README.md` = Reference documentation (what flags exist)
- `AGENT_PROMPT.md` = Reasoning instructions (when to use, how to interpret)

## Requirements

Julia with packages: `WAV`, `FFTW`

```julia
using Pkg; Pkg.add(["WAV", "FFTW"])
```

Optional: `ffmpeg` for `--ffmpeg` cross-validation.
