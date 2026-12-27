#!/usr/bin/env bash
set -euo pipefail
source_dir=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
temporary=$(mktemp -d)
trap 'rm -rf "$temporary"' EXIT
export HOME="$temporary/home with spaces"
plugins="$HOME/.config/amp/plugins"
installer="$source_dir/install.sh"
skill_dir="$HOME/.config/agents/skills/stacked-prs"

bash "$installer"
cmp "$source_dir/readiff.ts" "$plugins/readiff.ts"
cmp "$source_dir/desloppify.ts" "$plugins/desloppify.ts"
cmp "$source_dir/skills/stacked-prs/SKILL.md" "$skill_dir/SKILL.md"
cmp "$source_dir/skills/selfdocumenting/SKILL.md" "$HOME/.config/agents/skills/selfdocumenting/SKILL.md"
settings="$HOME/.config/amp/settings.json"
for name in desloppify branch-split; do
    cmp "$source_dir/../shared/$name.ts" "$plugins/../shared/$name.ts"
done
python3 - "$settings" <<'PY'
import json, sys
from pathlib import Path
path = Path(sys.argv[1])
assert json.loads(path.read_text()) == {"amp.keymap": {"thread.interrupt": ["ctrl+l", "esc esc"]}}
path.write_text(json.dumps({"amp.gauge": "cost", "amp.keymap": {
    "thread.interrupt": ["esc esc", "ctrl+k"], "thread.copyURL": "<leader> u"
}}))
PY
printf 'another plugin\n' > "$plugins/other.ts"
printf 'old plugin with local edits\n' > "$plugins/rediff.ts"
printf 'old guidance\n' > "$plugins/desloppify.ts"
printf 'old skill\n' > "$skill_dir/SKILL.md"
bash "$installer"
cmp "$source_dir/readiff.ts" "$plugins/readiff.ts"
cmp "$source_dir/desloppify.ts" "$plugins/desloppify.ts"
cmp "$source_dir/skills/stacked-prs/SKILL.md" "$skill_dir/SKILL.md"
cmp "$source_dir/skills/selfdocumenting/SKILL.md" "$HOME/.config/agents/skills/selfdocumenting/SKILL.md"
test ! -e "$plugins/rediff.ts"
backups=("$HOME"/.config/amp/plugin-backups/readiff-migration.*/rediff.ts)
test "${#backups[@]}" -eq 1
test "$(cat "${backups[0]}")" = 'old plugin with local edits'
python3 - "$settings" <<'PY'
import json, sys
from pathlib import Path
assert json.loads(Path(sys.argv[1]).read_text()) == {
    "amp.gauge": "cost", "amp.keymap": {
        "thread.interrupt": ["ctrl+l", "esc esc"], "thread.copyURL": "<leader> u"
    }
}
# An installation from the old editor needs Escape restored too.
settings = json.loads(Path(sys.argv[1]).read_text())
settings["amp.keymap"]["thread.interrupt"] = "ctrl+l"
Path(sys.argv[1]).write_text(json.dumps(settings))
PY
bash "$installer"
python3 - "$settings" <<'PY'
import json, sys
from pathlib import Path
assert json.loads(Path(sys.argv[1]).read_text()) == {
    "amp.gauge": "cost", "amp.keymap": {
        "thread.interrupt": ["ctrl+l", "esc esc"], "thread.copyURL": "<leader> u"
    }
}
PY
cp "$settings" "$temporary/expected-settings"
bash "$installer"
cmp "$settings" "$temporary/expected-settings"
backups=("$HOME"/.config/amp/plugin-backups/readiff-migration.*/rediff.ts)
test "${#backups[@]}" -eq 1
test "$(cat "$plugins/other.ts")" = 'another plugin'
rm "$plugins/readiff.ts" "$plugins/desloppify.ts"
for name in readiff rediff desloppify; do
    ln -s "$source_dir/readiff.ts" "$plugins/$name.ts"
    if bash "$installer"; then echo 'Unexpected Home Manager symlink replacement'; exit 1; fi
    test -L "$plugins/$name.ts"
    rm "$plugins/$name.ts"
    ln -s "$temporary/missing" "$plugins/$name.ts"
    if bash "$installer"; then echo 'Unexpected dangling symlink replacement'; exit 1; fi
    test -L "$plugins/$name.ts"
    rm "$plugins/$name.ts"
    mkdir "$plugins/$name.ts"
    if bash "$installer"; then echo 'Unexpected directory replacement'; exit 1; fi
    test -d "$plugins/$name.ts"
    rmdir "$plugins/$name.ts"
done
rm "$skill_dir/SKILL.md"
ln -s "$source_dir/skills/stacked-prs/SKILL.md" "$skill_dir/SKILL.md"
if bash "$installer"; then echo 'Unexpected skill file symlink replacement'; exit 1; fi
test -L "$skill_dir/SKILL.md"
rm "$skill_dir/SKILL.md"
rmdir "$skill_dir"
for target in "$source_dir/skills/stacked-prs" "$temporary/missing"; do
    ln -s "$target" "$skill_dir"
    if bash "$installer"; then echo 'Unexpected skill directory symlink replacement'; exit 1; fi
    test -L "$skill_dir"
    rm "$skill_dir"
done
mkdir "$skill_dir"
printf 'existing skill\n' > "$skill_dir/SKILL.md"
printf 'existing plugin\n' > "$plugins/readiff.ts"
printf 'existing guidance\n' > "$plugins/desloppify.ts"
for invalid in '{broken' '[]' '{"amp.keymap": []}'; do
    printf '%s' "$invalid" > "$settings"
    if bash "$installer"; then echo 'Unexpected invalid settings replacement'; exit 1; fi
    test "$(cat "$settings")" = "$invalid"
    test "$(cat "$plugins/readiff.ts")" = 'existing plugin'
    test "$(cat "$plugins/desloppify.ts")" = 'existing guidance'
    test "$(cat "$skill_dir/SKILL.md")" = 'existing skill'
done
rm "$settings"
ln -s "$temporary/expected-settings" "$settings"
if bash "$installer"; then echo 'Unexpected settings symlink replacement'; exit 1; fi
test -L "$settings"
test "$(cat "$plugins/readiff.ts")" = 'existing plugin'
test "$(cat "$plugins/desloppify.ts")" = 'existing guidance'
echo 'PASS: Amp plugins installer'
