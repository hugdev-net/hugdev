param(
  [string]$SkillPath = "C:\Users\62639\.codex\skills\wikipedia-zh-cn-markdown-cleaner"
)

$env:PYTHONUTF8 = "1"
$validator = "C:\Users\62639\.codex\skills\.system\skill-creator\scripts\quick_validate.py"

python $validator $SkillPath
exit $LASTEXITCODE
