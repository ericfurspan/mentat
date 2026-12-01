# Images

Notes for whoever redraws a picture here.

## Mentat's parts as a stack

An exploded stack of Mentat's five parts, with Mentat as the focal layer. `mentat-stack.svg` is the light version and `mentat-stack-dark.svg` the dark one; [architecture.md](../architecture.md) embeds the pair under "Parts".

### Input list

Each part is a name over bulleted lines, each line starting "• ". Only the Mentat slab carries a few small wordless cards on its top face; no slab carries words. The label column is widened, and the object shifted left, so every line fits. Citations are at commit 1eb319c.

Parts, top to bottom, with each line exactly as drawn:

1. You -- rules.md:3
   - • ask for a change in plain words -- README.md:37
   - • agree the spec before building -- README.md:37
   - • decide outcomes, scope, cost, risk -- rules.md:22
   - • merge every pull request on GitHub -- rules.md:35, README.md:41
2. Claude Code -- rules.md:3
   - • main session plans and sorts findings -- rules.md:3, README.md:39
   - • builder codes in its own worktree -- rules.md:9, agents/builder.md:7
   - • fresh-context Claude reviews by default -- rules.md:3, skills/review/SKILL.md:28
   - • agents never merge or deploy -- rules.md:38, rules.md:40
3. Mentat (focal) -- docs/architecture.md:5, :11
   - • startup hook loads rules.md -- docs/architecture.md:5, hooks/session-start:24
   - • skills: plan, backlog, build, pr, review -- docs/architecture.md:6
   - • agents: builder and plan checker -- docs/architecture.md:7
   - • mentat command: reviews and checks -- docs/architecture.md:10
4. Hooks -- docs/architecture.md:8, :9, :29
   - • merge hook denies agents' merges -- docs/architecture.md:21
   - • opt-in git hooks refuse likely secrets -- docs/architecture.md:9, :22
   - • git hooks block default-branch pushes -- docs/architecture.md:22
   - • optional public-text hook stops private words -- docs/architecture.md:23, :11, README.md:50
   - • nets for mistakes, not walls -- docs/architecture.md:29
5. Integrations -- README.md:20, README.md:47, README.md:49
   - • git: branches and pushes -- README.md:21, README.md:39
   - • gh: pull requests on GitHub -- README.md:20, README.md:39
   - • GitHub issues: the default backlog -- skills/backlog/SKILL.md:7
   - • Linear instead, optional module -- README.md:49
   - • Codex as outside reviewer, optional -- README.md:47

### Skill

Drawn with the [diagram-design](https://github.com/cathrynlavery/diagram-design) skill at commit 795eec47fd376e5dda0b9e056a49520060cd2f13, MIT licensed, using its exploded type (`skills/diagram-design/references/type-exploded.md`).

### Export

From a checkout of that commit:

1. Write the light HTML source as the exploded type says, and derive the dark source from it by changing colors only.
2. Check each source:
   ```
   python3 -I skills/diagram-design/scripts/self_check.py --offline <html>
   python3 -I skills/diagram-design/scripts/verify_geometry.py <html>
   python3 -E -s scripts/verify-exploded.py <html>
   ```
   The last one imports a sibling module, so it runs without `-I`.
3. Export each source:
   ```
   python3 -I skills/diagram-design/scripts/export_svg.py --system-fonts <html> <svg>
   ```
4. Insert the skill's MIT license as one XML comment after each SVG's first line.
5. Check each SVG: valid XML, no outside reference, no script or `foreignObject`, and text contrast at least 4.5:1.
6. Render each SVG with headless Chrome at the SVG's own width and height, at 1x and 2x, and look at both images: every label is inside the canvas, no line overlaps another, and the dark version reads on a dark background. `<chrome>` is the Chrome executable:
   ```
   "<chrome>" --headless --disable-gpu --hide-scrollbars --force-device-scale-factor=1 --window-size=<width>,<height> --screenshot=<png> file://<absolute path to svg>
   ```
   Run it again with `--force-device-scale-factor=2` for the 2x image.
