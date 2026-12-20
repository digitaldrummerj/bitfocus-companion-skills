#!/usr/bin/env pwsh
#Requires -Version 7
<#
.SYNOPSIS
    Self-contained integration tests for scripts/validate-template.ps1 (no Pester).
.DESCRIPTION
    Builds a fixture v2-style JS template + a known-good module + a known-bad module,
    runs the validator as a child process (so its `exit` doesn't kill this runner), and
    asserts on the -Json findings. Expectations are derived from the template, so the
    fixture template ships a package.json, manifest.json, LICENSE, and devDependencies.

    Run:  pwsh plugins/companion-module-review/scripts/tests/ValidateTemplate.Tests.ps1
#>

$ErrorActionPreference = 'Stop'
$validator = Join-Path $PSScriptRoot '..' 'validate-template.ps1'

$script:pass = 0; $script:fail = 0
function Ok($cond, $msg) {
    if ($cond) { $script:pass++; Write-Host "  PASS  $msg" -ForegroundColor Green }
    else       { $script:fail++; Write-Host "  FAIL  $msg" -ForegroundColor Red }
}
function Set-File($Path, $Content) {
    New-Item -ItemType Directory -Path (Split-Path -Parent $Path) -Force | Out-Null
    Set-Content -LiteralPath $Path -Value $Content -Encoding utf8 -NoNewline
}
function Invoke-Validator($ModuleDir, $TemplateDir) {
    $out = & pwsh -NoProfile -File $validator -ModuleDir $ModuleDir -TemplateDir $TemplateDir -Json 2>$null
    return ($out | ConvertFrom-Json)
}
# Same, but with extra switches and the child's exit code captured. The plain
# Invoke-Validator above deliberately passes no freshness switch: every legacy fixture
# template is a non-git directory, so those calls double as the regression guard proving
# the freshness gate stays silent on an explicitly-passed -TemplateDir.
function Invoke-ValidatorArgs($ModuleDir, $TemplateDir, [string[]]$Extra) {
    $argv = @('-NoProfile', '-File', $validator, '-ModuleDir', $ModuleDir, '-TemplateDir', $TemplateDir, '-Json') + @($Extra)
    $out = & pwsh @argv 2>$null
    $code = $LASTEXITCODE
    $parsed = if ($out) { $out | ConvertFrom-Json } else { $null }
    return [pscustomobject]@{ Result = $parsed; ExitCode = $code }
}

# Git fixtures for the freshness tests. `git clone <local path>` produces a clone whose
# origin is a filesystem path and whose HEAD tracks a branch — `git ls-remote` resolves it
# with zero network, so advancing the "upstream" by one commit makes the clone
# deterministically stale. Nothing here touches GitHub.
function Git-Q($Dir, [string[]]$Argv) {
    & git -C $Dir -c user.name='t' -c user.email='t@t' -c commit.gpgsign=false @Argv 2>$null | Out-Null
}
function New-GitTemplate($Dir) {
    & git -C $Dir init -q 2>$null | Out-Null
    Git-Q $Dir @('checkout', '-q', '-B', 'main')
    Git-Q $Dir @('add', '-A')
    Git-Q $Dir @('commit', '-q', '-m', 'init')
    return $Dir
}
function New-TemplateClone($Upstream, $Dest) {
    & git clone -q $Upstream $Dest 2>$null | Out-Null
    return $Dest
}
function Add-UpstreamCommit($Dir, $RelPath, $Content) {
    Set-File (Join-Path $Dir $RelPath) $Content
    Git-Q $Dir @('add', '-A')
    Git-Q $Dir @('commit', '-q', '-m', "add $RelPath")
}
function Find-Findings($Result, $Id, $File) {
    return @($Result.findings | Where-Object { $_.id -eq $Id -and ($null -eq $File -or $_.file -eq $File) })
}

# The cache would make "advance upstream, re-check" non-deterministic. Disabled for the
# whole suite except where a test explicitly re-enables it.
$script:prevTtl = $env:COMPANION_TEMPLATE_FRESHNESS_TTL
$env:COMPANION_TEMPLATE_FRESHNESS_TTL = '0'

$gitignore = "node_modules/`npackage-lock.json`n/pkg`n/*.tgz`nDEBUG-*`n/.yarn"

# .yarnrc.yml — Bitfocus hardened the template's copy on 2026-06-24 (1 key → 4). It is
# compared by parsed key, not raw text, so only a missing/extra key or a conflicting
# value is a divergence.
$yarnrcTpl   = "nodeLinker: node-modules`nenableScripts: false`nnpmMinimalAgeGate: 3d`nnpmPreapprovedPackages:`n  - `"@companion-module/*`""
# Same four keys reordered, with blank lines and a single-quoted glob: cosmetic only.
$yarnrcCosmetic = "npmPreapprovedPackages:`n  - '@companion-module/*'`n`nenableScripts: false`n`nnodeLinker: node-modules`n`nnpmMinimalAgeGate: 3d"
# The pre-2026-06-24 template contents, still shipped by older modules.
$yarnrcOld   = "nodeLinker: node-modules"
# LICENSE must carry the template's licence text. The copyright line is the module author's
# and is never compared; wrapping and the "The MIT License" title spelling don't matter.
$licenseTpl       = "MIT License`n`nCopyright (c) 2025 Template Author`n`nPermission is hereby granted, free of charge, to any person obtaining a copy`nof this software."
$licenseCopyright = "MIT License`n`nCopyright (c) 2026 Jane Dev`n`nPermission is hereby granted, free of charge, to any person obtaining a copy`nof this software."
$licenseTheMit    = "The MIT License`n`nCopyright (c) 2026 Jane Dev`n`nPermission is hereby granted, free of charge, to any person obtaining a copy`nof this software."
$licenseRewrapped = "MIT License`n`nCopyright (c) 2024-2026 Jane Dev`n`nPermission is hereby granted, free of charge, to any person obtaining`na copy of this software."
$licenseBody      = "MIT License`n`nCopyright (c) 2025 Template Author`n`nPermission is hereby granted, for a fee, to any person obtaining a copy`nof this software."
$licenseShort     = "MIT License`n`nCopyright (c) 2025 Template Author"

$root = Join-Path ([System.IO.Path]::GetTempPath()) "validatetpl-$([System.IO.Path]::GetRandomFileName())"
try {
    # ── Fixture template (v2-style JS) ───────────────────────────────────────
    $tpl = Join-Path $root 'companion-module-template-js'
    Set-File (Join-Path $tpl '.gitattributes')  "* text=auto eol=lf"
    Set-File (Join-Path $tpl '.gitignore')       $gitignore
    Set-File (Join-Path $tpl '.prettierignore')  "package.json`n/LICENSE.md"
    Set-File (Join-Path $tpl '.yarnrc.yml')      $yarnrcTpl
    Set-File (Join-Path $tpl 'LICENSE')          $licenseTpl
    Set-File (Join-Path $tpl 'package.json') (@'
{
  "name": "your-module-name",
  "version": "0.1.0",
  "main": "src/main.js",
  "scripts": { "format": "prettier -w .", "package": "companion-module-build" },
  "license": "MIT",
  "repository": { "type": "git", "url": "git+https://github.com/bitfocus/companion-module-your-module-name.git" },
  "engines": { "node": "^22.20", "yarn": "^4" },
  "dependencies": { "@companion-module/base": "~2.0.4" },
  "devDependencies": { "@companion-module/tools": "^3.0.1", "prettier": "^3.8.3" },
  "prettier": "@companion-module/tools/.prettierrc.json",
  "packageManager": "yarn@4.12.0"
}
'@)
    Set-File (Join-Path $tpl 'companion/manifest.json') (@'
{
  "type": "connection",
  "id": "your-module-name",
  "name": "your-module-name",
  "maintainers": [ { "name": "Your name", "email": "Your email" } ],
  "repository": "git+https://github.com/bitfocus/companion-module-your-module-name.git",
  "runtime": { "type": "node22", "api": "nodejs-ipc", "entrypoint": "../src/main.js" },
  "keywords": []
}
'@)

    # ── GOOD module (matches template) ───────────────────────────────────────
    $good = Join-Path $root 'companion-module-foo'
    Set-File (Join-Path $good '.gitattributes')  "* text=auto eol=lf"
    Set-File (Join-Path $good '.gitignore')      "$gitignore`n.idea/`n*.log"   # extra entries OK (subset check)
    Set-File (Join-Path $good '.prettierignore')  "package.json`n/LICENSE.md"
    Set-File (Join-Path $good '.yarnrc.yml')      $yarnrcCosmetic   # reordered/quoted differently — must still pass
    Set-File (Join-Path $good 'LICENSE')          $licenseTpl
    Set-File (Join-Path $good 'yarn.lock')        "# yarn lockfile"
    Set-File (Join-Path $good 'src/main.js')      "// entry"
    Set-File (Join-Path $good 'companion/HELP.md') "# Foo`n`nThis module controls a Foo device.`nConfigure host and port.`nActions: play, stop.`nFeedbacks: playing state.`nTroubleshooting: check the network."
    Set-File (Join-Path $good 'package.json') (@'
{
  "name": "foo",
  "version": "1.2.0",
  "main": "src/main.js",
  "scripts": { "format": "prettier -w .", "package": "companion-module-build" },
  "license": "MIT",
  "repository": { "type": "git", "url": "git+https://github.com/bitfocus/companion-module-foo.git" },
  "engines": { "node": "^22.20", "yarn": "^4" },
  "dependencies": { "@companion-module/base": "~2.0.4" },
  "devDependencies": { "@companion-module/tools": "^3.0.1", "prettier": "^3.8.3" },
  "prettier": "@companion-module/tools/.prettierrc.json",
  "packageManager": "yarn@4.12.0"
}
'@)
    Set-File (Join-Path $good 'companion/manifest.json') (@'
{
  "type": "connection",
  "id": "foo",
  "name": "foo",
  "maintainers": [ { "name": "Jane Dev", "email": "jane@example.com" } ],
  "repository": "git+https://github.com/bitfocus/companion-module-foo.git",
  "runtime": { "type": "node22", "api": "nodejs-ipc", "entrypoint": "../src/main.js" },
  "keywords": ["lighting", "osc"]
}
'@)

    Write-Host "GOOD module"
    $g = Invoke-Validator $good $tpl
    Ok ($g.counts.critical -eq 0) "no critical findings (got $($g.counts.critical): $(@($g.findings | ForEach-Object { $_.id }) -join ','))"
    $gYarn = @($g.findings | Where-Object { $_.id -eq 'CONFIG-DIFF' -and $_.file -eq '.yarnrc.yml' })
    Ok ($gYarn.Count -eq 0) "does not flag .yarnrc.yml for key order, blank lines, or quote style"

    # ── GOOD module with a non-template entry filename (src/index.js) ─────────
    # Mirrors real modules (e.g. dashmaster-2k) that name their entry src/index.js.
    # main + entrypoint reference the existing file and agree → no entry findings.
    $good2 = Join-Path $root 'companion-module-idx'
    Set-File (Join-Path $good2 '.gitattributes')   "* text=auto eol=lf"
    Set-File (Join-Path $good2 '.gitignore')       $gitignore
    Set-File (Join-Path $good2 '.prettierignore')  "package.json`n/LICENSE.md"
    Set-File (Join-Path $good2 '.yarnrc.yml')      $yarnrcTpl
    Set-File (Join-Path $good2 'LICENSE')          $licenseTpl
    Set-File (Join-Path $good2 'yarn.lock')        "# yarn lockfile"
    Set-File (Join-Path $good2 'src/index.js')     "// entry"
    Set-File (Join-Path $good2 'companion/HELP.md') "# Idx`n`nThis module controls an Idx device.`nConfigure host and port.`nActions: play, stop.`nFeedbacks: playing state.`nTroubleshooting: check the network."
    Set-File (Join-Path $good2 'package.json') (@'
{
  "name": "idx",
  "version": "1.2.0",
  "main": "src/index.js",
  "scripts": { "format": "prettier -w .", "package": "companion-module-build" },
  "license": "MIT",
  "repository": { "type": "git", "url": "git+https://github.com/bitfocus/companion-module-idx.git" },
  "engines": { "node": "^22.20", "yarn": "^4" },
  "dependencies": { "@companion-module/base": "~2.0.4" },
  "devDependencies": { "@companion-module/tools": "^3.0.1", "prettier": "^3.8.3" },
  "prettier": "@companion-module/tools/.prettierrc.json",
  "packageManager": "yarn@4.12.0"
}
'@)
    Set-File (Join-Path $good2 'companion/manifest.json') (@'
{
  "type": "connection",
  "id": "idx",
  "name": "idx",
  "maintainers": [ { "name": "Jane Dev", "email": "jane@example.com" } ],
  "repository": "git+https://github.com/bitfocus/companion-module-idx.git",
  "runtime": { "type": "node22", "api": "nodejs-ipc", "entrypoint": "../src/index.js" },
  "keywords": ["lighting", "osc"]
}
'@)

    Write-Host "GOOD module (src/index.js entry)"
    $g2 = Invoke-Validator $good2 $tpl
    $g2ids = @($g2.findings | ForEach-Object { $_.id })
    Ok ($g2.counts.critical -eq 0)               "no critical findings for src/index.js entry (got $($g2.counts.critical): $($g2ids -join ','))"
    Ok (-not ($g2ids -contains 'PKG-MAIN'))      "does not flag src/index.js main (exists)"
    Ok (-not ($g2ids -contains 'MAN-RUNTIME'))   "does not flag ../src/index.js entrypoint"
    Ok (-not ($g2ids -contains 'ENTRY-MISMATCH')) "main and entrypoint agree"
    Ok (-not ($g2ids -contains 'FILE-MISSING'))  "does not require src/main.js by name"

    # ── JS module that declares a `typescript` devDependency ─────────────────
    # `typescript` is a standard peer of typescript-eslint for linting plain-JS modules
    # with flat config, NOT a TS signal. The module must validate as JS (no tsconfig /
    # .husky / build-script criticals). Regression: yunxi-yolobox v1.0.3.
    $jsTsDep = Join-Path $root 'companion-module-jstsdep'
    Set-File (Join-Path $jsTsDep '.gitattributes')  "* text=auto eol=lf"
    Set-File (Join-Path $jsTsDep '.gitignore')      $gitignore
    Set-File (Join-Path $jsTsDep '.prettierignore') "package.json`n/LICENSE.md"
    Set-File (Join-Path $jsTsDep '.yarnrc.yml')     $yarnrcTpl
    Set-File (Join-Path $jsTsDep 'LICENSE')         $licenseTpl
    Set-File (Join-Path $jsTsDep 'yarn.lock')       "# yarn lockfile"
    Set-File (Join-Path $jsTsDep 'src/main.js')     "// entry"
    Set-File (Join-Path $jsTsDep 'companion/HELP.md') "# Jstsdep`n`nThis module controls a device.`nConfigure host and port.`nActions: play, stop.`nFeedbacks: playing state.`nTroubleshooting: check the network."
    Set-File (Join-Path $jsTsDep 'package.json') (@'
{
  "name": "jstsdep",
  "version": "1.2.0",
  "main": "src/main.js",
  "scripts": { "format": "prettier -w .", "package": "companion-module-build" },
  "license": "MIT",
  "repository": { "type": "git", "url": "git+https://github.com/bitfocus/companion-module-jstsdep.git" },
  "engines": { "node": "^22.20", "yarn": "^4" },
  "dependencies": { "@companion-module/base": "~2.0.4" },
  "devDependencies": { "@companion-module/tools": "^3.0.1", "prettier": "^3.8.3", "typescript": "^5.6.0", "typescript-eslint": "^8.44.1" },
  "prettier": "@companion-module/tools/.prettierrc.json",
  "packageManager": "yarn@4.12.0"
}
'@)
    Set-File (Join-Path $jsTsDep 'companion/manifest.json') (@'
{
  "type": "connection",
  "id": "jstsdep",
  "name": "jstsdep",
  "maintainers": [ { "name": "Jane Dev", "email": "jane@example.com" } ],
  "repository": "git+https://github.com/bitfocus/companion-module-jstsdep.git",
  "runtime": { "type": "node22", "api": "nodejs-ipc", "entrypoint": "../src/main.js" },
  "keywords": ["lighting", "osc"]
}
'@)

    Write-Host "JS module with a typescript devDependency"
    $jtd = Invoke-Validator $jsTsDep $tpl
    $jtdMissing = @($jtd.findings | Where-Object { $_.id -eq 'FILE-MISSING' -and $_.file -in @('tsconfig.json','tsconfig.build.json','.husky/pre-commit') })
    Ok ($jtd.language -eq 'JS')        "classifies as JS despite the typescript devDependency"
    Ok ($jtdMissing.Count -eq 0)       "does not demand TS-only files (tsconfig/.husky)"
    Ok ($jtd.counts.critical -eq 0)    "no critical findings (got $($jtd.counts.critical): $(@($jtd.findings | ForEach-Object { $_.id }) -join ','))"

    # ── TS template + modules: tsconfig jest-hint exception ──────────────────
    # The template's compilerOptions.types ships a commented-out jest hint:
    #   "types": ["node" /* , "jest" ] // uncomment this if using jest */]
    # Deleting that dead comment (leaving ["node"]) is an accepted divergence and
    # must NOT raise CONFIG-DIFF; a real change (node16) still must.
    $tsTpl = Join-Path $root 'companion-module-template-ts'
    Set-File (Join-Path $tsTpl '.gitattributes')  "* text=auto eol=lf"
    Set-File (Join-Path $tsTpl '.gitignore')       $gitignore
    Set-File (Join-Path $tsTpl '.prettierignore')  "package.json`n/LICENSE.md"
    Set-File (Join-Path $tsTpl '.yarnrc.yml')      $yarnrcTpl
    Set-File (Join-Path $tsTpl 'LICENSE')          $licenseTpl
    Set-File (Join-Path $tsTpl 'eslint.config.mjs') "export default []"
    Set-File (Join-Path $tsTpl 'tsconfig.build.json') "{ `"extends`": `"./tsconfig.json`" }"
    Set-File (Join-Path $tsTpl 'tsconfig.json') "{`n`t`"compilerOptions`": {`n`t`t`"types`": [`"node`" /* , `"jest`" ] // uncomment this if using jest */]`n`t}`n}"

    function New-TsModule($name, $typesLine) {
        $dir = Join-Path $root "companion-module-$name"
        Set-File (Join-Path $dir '.gitattributes')  "* text=auto eol=lf"
        Set-File (Join-Path $dir '.gitignore')      $gitignore
        Set-File (Join-Path $dir '.prettierignore') "package.json`n/LICENSE.md"
        Set-File (Join-Path $dir '.yarnrc.yml')     $yarnrcTpl
        Set-File (Join-Path $dir 'LICENSE')         $licenseTpl
        Set-File (Join-Path $dir 'eslint.config.mjs') "export default []"
        Set-File (Join-Path $dir 'tsconfig.build.json') "{ `"extends`": `"./tsconfig.json`" }"
        Set-File (Join-Path $dir 'tsconfig.json')   "{`n`t`"compilerOptions`": {`n`t`t$typesLine`n`t}`n}"
        Set-File (Join-Path $dir '.husky/pre-commit') "yarn lint-staged"
        Set-File (Join-Path $dir 'yarn.lock')       "# yarn lockfile"
        Set-File (Join-Path $dir 'src/main.ts')     "// entry"
        Set-File (Join-Path $dir 'companion/HELP.md') "# $name`n`nThis module controls a device.`nConfigure host and port.`nActions: play, stop.`nFeedbacks: playing state.`nTroubleshooting: check the network."
        Set-File (Join-Path $dir 'package.json') (@"
{
  "name": "$name",
  "version": "1.2.0",
  "main": "src/main.ts",
  "scripts": { "format": "prettier -w .", "package": "companion-module-build" },
  "license": "MIT",
  "repository": { "type": "git", "url": "git+https://github.com/bitfocus/companion-module-$name.git" },
  "engines": { "node": "^22.20", "yarn": "^4" },
  "dependencies": { "@companion-module/base": "~2.0.4" },
  "devDependencies": { "@companion-module/tools": "^3.0.1", "prettier": "^3.8.3" },
  "prettier": "@companion-module/tools/.prettierrc.json",
  "packageManager": "yarn@4.12.0"
}
"@)
        Set-File (Join-Path $dir 'companion/manifest.json') (@"
{
  "type": "connection",
  "id": "$name",
  "name": "$name",
  "maintainers": [ { "name": "Jane Dev", "email": "jane@example.com" } ],
  "repository": "git+https://github.com/bitfocus/companion-module-$name.git",
  "runtime": { "type": "node22", "api": "nodejs-ipc", "entrypoint": "../src/main.ts" },
  "keywords": ["lighting", "osc"]
}
"@)
        return $dir
    }

    $tsGood = New-TsModule 'tsgood' '"types": ["node"]'                # jest hint removed
    $tsBad  = New-TsModule 'tsbad'  '"types": ["node16"]'              # real divergence

    Write-Host "TS module (tsconfig jest hint removed)"
    $tg = Invoke-Validator $tsGood $tsTpl
    $tgConfigDiffs = @($tg.findings | Where-Object { $_.id -eq 'CONFIG-DIFF' -and $_.file -eq 'tsconfig.json' })
    Ok ($tgConfigDiffs.Count -eq 0) "does not flag tsconfig.json when only the commented jest hint was removed"

    Write-Host "TS module (real tsconfig divergence)"
    $tb = Invoke-Validator $tsBad $tsTpl
    $tbConfigDiffs = @($tb.findings | Where-Object { $_.id -eq 'CONFIG-DIFF' -and $_.file -like 'tsconfig*.json' })
    Ok ($tbConfigDiffs.Count -eq 0) "a real tsconfig.json divergence (node16) is never a blocking CONFIG-DIFF"
    $tbNotes = @($tb.findings | Where-Object { $_.id -eq 'TSCONFIG-DIFF' -and $_.file -eq 'tsconfig.json' })
    Ok ($tbNotes.Count -eq 1 -and $tbNotes[0].severity -eq 'Info') "…it is one Info TSCONFIG-DIFF note (📝 Additional Notes)"

    # ── tsconfig.json may be widened to type-check tests (accepted deviation) ──
    # Real-template shape. tsconfig.json is the editor/typecheck config; widening it with test
    # globs, extra types, rootDir and noEmit is accepted (Info). tsconfig.build.json is the
    # build config and is compared exactly. Any other tsconfig difference is an Info
    # TSCONFIG-DIFF note — never a blocking CONFIG-DIFF (the build check catches a broken build).
    $devTpl = Join-Path $root 'companion-module-template-ts-devscope'
    Copy-Item -Recurse -Force $tsTpl $devTpl
    $devTplTsconfig = "{`n`t`"extends`": `"./tsconfig.build.json`",`n`t`"include`": [`"src/**/*.ts`"],`n`t`"exclude`": [`"node_modules/**`"],`n`t`"compilerOptions`": {`n`t`t`"types`": [`"node`" /* , `"jest`" ] // uncomment this if using jest */]`n`t}`n}"
    Set-File (Join-Path $devTpl 'tsconfig.json') $devTplTsconfig

    function New-DevScopeModule($name, $tsconfigJson) {
        $dir = New-TsModule $name '"types": ["node"]'
        Set-File (Join-Path $dir 'tsconfig.json') $tsconfigJson
        return $dir
    }
    function Get-TsconfigJsonFindings($result, $id) { @($result.findings | Where-Object { $_.id -eq $id -and $_.file -eq 'tsconfig.json' }) }

    Write-Host "tsconfig.json widened for tests (the migrated-module shape)"
    $dsGood = New-DevScopeModule 'dsgood' "{`n`t`"extends`": `"./tsconfig.build.json`",`n`t`"include`": [`"src/**/*.ts`", `"scripts/**/*.ts`", `"tests/**/*.ts`", `"vitest.config.ts`"],`n`t`"exclude`": [`"node_modules/**`"],`n`t`"compilerOptions`": {`n`t`t`"rootDir`": `"./`",`n`t`t`"noEmit`": true,`n`t`t`"types`": [`"node`", `"vitest/globals`"]`n`t}`n}"
    $rds = Invoke-Validator $dsGood $devTpl
    Ok ((Get-TsconfigJsonFindings $rds 'CONFIG-DIFF').Count -eq 0)          "test include globs + rootDir/noEmit + extra types are not a CONFIG-DIFF"
    $dsInfo = Get-TsconfigJsonFindings $rds 'TSCONFIG-DEV-SCOPE'
    Ok ($dsInfo.Count -eq 1 -and $dsInfo[0].severity -eq 'Info')            "…they are one Info TSCONFIG-DEV-SCOPE note"
    Ok ($dsInfo.Count -eq 1 -and $dsInfo[0].message -match 'tests/\*\*/\*\.ts' -and $dsInfo[0].message -match 'rootDir') "…which lists what was widened"

    Write-Host "tsconfig.json identical apart from the jest hint"
    $dsSame = New-DevScopeModule 'dssame' "{`n`t`"extends`": `"./tsconfig.build.json`",`n`t`"include`": [`"src/**/*.ts`"],`n`t`"exclude`": [`"node_modules/**`"],`n`t`"compilerOptions`": {`n`t`t`"types`": [`"node`"]`n`t}`n}"
    $rsame = Invoke-Validator $dsSame $devTpl
    Ok ((Get-TsconfigJsonFindings $rsame 'CONFIG-DIFF').Count -eq 0 -and (Get-TsconfigJsonFindings $rsame 'TSCONFIG-DEV-SCOPE').Count -eq 0) "no finding at all when nothing was widened"

    Write-Host "tsconfig.json with a real compiler-option change"
    $dsStrict = New-DevScopeModule 'dsstrict' "{`n`t`"extends`": `"./tsconfig.build.json`",`n`t`"include`": [`"src/**/*.ts`", `"tests/**/*.ts`"],`n`t`"exclude`": [`"node_modules/**`"],`n`t`"compilerOptions`": {`n`t`t`"strict`": false,`n`t`t`"types`": [`"node`"]`n`t}`n}"
    $rstrict = Invoke-Validator $dsStrict $devTpl
    Ok ((Get-TsconfigJsonFindings $rstrict 'CONFIG-DIFF').Count -eq 0)      "an extra compiler option (strict) is not a CONFIG-DIFF"
    $sd = Get-TsconfigJsonFindings $rstrict 'TSCONFIG-DIFF'
    Ok ($sd.Count -eq 1 -and $sd[0].severity -eq 'Info' -and $sd[0].message -match 'compilerOptions\.strict') "…it is an Info TSCONFIG-DIFF naming it"

    Write-Host "tsconfig.json that drops the template's src include"
    $dsDrop = New-DevScopeModule 'dsdrop' "{`n`t`"extends`": `"./tsconfig.build.json`",`n`t`"include`": [`"tests/**/*.ts`"],`n`t`"exclude`": [`"node_modules/**`"],`n`t`"compilerOptions`": { `"types`": [`"node`"] }`n}"
    $rdrop = Invoke-Validator $dsDrop $devTpl
    Ok ((Get-TsconfigJsonFindings $rdrop 'CONFIG-DIFF').Count -eq 0 -and (Get-TsconfigJsonFindings $rdrop 'TSCONFIG-DIFF').Count -eq 1) "removing a template include entry is a TSCONFIG-DIFF note"

    Write-Host "tsconfig.json that changes extends"
    $dsExt = New-DevScopeModule 'dsext' "{`n`t`"extends`": `"@tsconfig/node22/tsconfig.json`",`n`t`"include`": [`"src/**/*.ts`", `"tests/**/*.ts`"],`n`t`"exclude`": [`"node_modules/**`"],`n`t`"compilerOptions`": { `"types`": [`"node`"] }`n}"
    $rext = Invoke-Validator $dsExt $devTpl
    Ok ((Get-TsconfigJsonFindings $rext 'CONFIG-DIFF').Count -eq 0 -and (Get-TsconfigJsonFindings $rext 'TSCONFIG-DIFF').Count -eq 1) "a different extends is a TSCONFIG-DIFF note"

    Write-Host "tsconfig.build.json is never widened"
    $dsBuild = New-DevScopeModule 'dsbuild' $devTplTsconfig
    Set-File (Join-Path $dsBuild 'tsconfig.build.json') "{ `"extends`": `"./tsconfig.json`", `"include`": [`"tests/**/*.ts`"] }"
    $rbuild = Invoke-Validator $dsBuild $devTpl
    Ok (@($rbuild.findings | Where-Object { $_.id -eq 'CONFIG-DIFF' -and $_.file -eq 'tsconfig.build.json' }).Count -eq 0) "a tsconfig.build.json divergence is not a blocking CONFIG-DIFF"
    $bn = @($rbuild.findings | Where-Object { $_.id -eq 'TSCONFIG-DIFF' -and $_.file -eq 'tsconfig.build.json' })
    Ok ($bn.Count -eq 1 -and $bn[0].severity -eq 'Info') "…it is an Info TSCONFIG-DIFF note (no dev-scope allowance for the build config)"
    Ok ($bn.Count -eq 1 -and $bn[0].message -match [regex]::Escape('"tests/**/*.ts"')) "…and its message keeps glob paths intact (/**/ inside a string is not a comment)"

    # ── Root tool config files are not misplaced source ───────────────────────
    Write-Host "root tool config files (vitest.config.ts etc.)"
    $cfgMod = New-DevScopeModule 'rootcfg' $devTplTsconfig
    Set-File (Join-Path $cfgMod 'vitest.config.ts')  "export default {}"
    Set-File (Join-Path $cfgMod 'vite.config.js')    "export default {}"
    Set-File (Join-Path $cfgMod 'jest.config.ts')    "export default {}"
    Set-File (Join-Path $cfgMod 'vitest.workspace.config.ts') "export default []"
    $rcfg = Invoke-Validator $cfgMod $devTpl
    Ok (@($rcfg.findings | Where-Object { $_.id -eq 'SRC-AT-ROOT' }).Count -eq 0) "vitest/vite/jest *.config.(ts|js) at the root are not SRC-AT-ROOT"
    Set-File (Join-Path $cfgMod 'helpers.ts')        "export const x = 1"
    Set-File (Join-Path $cfgMod 'config.ts')         "export const y = 2"
    $rcfg2 = Invoke-Validator $cfgMod $devTpl
    $rootHits = @($rcfg2.findings | Where-Object { $_.id -eq 'SRC-AT-ROOT' } | ForEach-Object { $_.file } | Sort-Object)
    Ok (($rootHits -join ',') -eq 'config.ts,helpers.ts') "real root source (helpers.ts, config.ts) is still flagged (got $($rootHits -join ','))"

    # ── eslint.config.mjs may add test-scoped overrides (accepted deviation) ──
    $esTpl = Join-Path $root 'companion-module-template-ts-eslint'
    Copy-Item -Recurse -Force $tsTpl $esTpl
    $esTplText = "import { generateEslintConfig } from '@companion-module/tools/eslint/config.mjs'`n`nexport default generateEslintConfig({`n`tenableTypescript: true,`n})"
    Set-File (Join-Path $esTpl 'eslint.config.mjs') $esTplText
    $esHead = "import { generateEslintConfig } from '@companion-module/tools/eslint/config.mjs'`n`nconst baseConfig = await generateEslintConfig({`n`tenableTypescript: true,`n})`n`n"
    function New-EslintModule($name, $eslintText) {
        $dir = New-TsModule $name '"types": ["node"]'
        Set-File (Join-Path $dir 'eslint.config.mjs') $eslintText
        return $dir
    }
    function Get-EslintFindings($result, $id) { @($result.findings | Where-Object { $_.id -eq $id -and $_.file -eq 'eslint.config.mjs' }) }

    Write-Host "eslint.config.mjs with a test-only override (the migrated-module shape)"
    $esGood = New-EslintModule 'esgood' ($esHead + "export default [`n`t...baseConfig,`n`t{`n`t`t// tests import devDependencies`n`t`tfiles: ['tests/**/*.ts', 'vitest.config.ts'],`n`t`trules: {`n`t`t`t'n/no-unpublished-import': 'off',`n`t`t`t'@typescript-eslint/unbound-method': 'off',`n`t`t},`n`t},`n]")
    $res = Invoke-Validator $esGood $esTpl
    Ok ((Get-EslintFindings $res 'CONFIG-DIFF').Count -eq 0)              "a test-scoped override is not a CONFIG-DIFF"
    $esInfo = Get-EslintFindings $res 'ESLINT-TEST-SCOPE'
    Ok ($esInfo.Count -eq 1 -and $esInfo[0].severity -eq 'Info' -and $esInfo[0].message -match 'tests/\*\*/\*\.ts') "…it is one Info ESLINT-TEST-SCOPE naming the globs"

    Write-Host "eslint.config.mjs via const + export default identifier"
    $esConst = New-EslintModule 'esconst' ($esHead + "const customConfig = [`n`t...baseConfig,`n`t{ files: ['src/**/*.test.ts', '__mocks__/**/*.ts'], rules: { 'n/no-unpublished-import': 'off' } },`n]`n`nexport default customConfig")
    $rconst = Invoke-Validator $esConst $esTpl
    Ok ((Get-EslintFindings $rconst 'CONFIG-DIFF').Count -eq 0 -and (Get-EslintFindings $rconst 'ESLINT-TEST-SCOPE').Count -eq 1) "the const + export default form with test-file globs is accepted"

    # Extending the template's generateEslintConfig is accepted (reviewer rule, 2026-10-30):
    # extra imports, extra options, src/ or global blocks, blocks before the base config.
    function Test-Extends($name, $text, $label) {
        $r = Invoke-Validator (New-EslintModule $name $text) $esTpl
        $info = Get-EslintFindings $r 'ESLINT-EXTENDS'
        Ok ((Get-EslintFindings $r 'CONFIG-DIFF').Count -eq 0 -and $info.Count -eq 1 -and $info[0].severity -eq 'Info') $label
        return $info
    }

    Write-Host "eslint.config.mjs with an override that reaches src/"
    $null = Test-Extends 'essrc' ($esHead + "export default [`n`t...baseConfig,`n`t{ files: ['src/**/*.ts'], rules: { 'no-unused-vars': 'off' } },`n]") "an override on src/** extends the template: Info ESLINT-EXTENDS, no CONFIG-DIFF"

    Write-Host "eslint.config.mjs with an unscoped (global) rule override"
    $null = Test-Extends 'esglobal' ($esHead + "export default [`n`t...baseConfig,`n`t{ rules: { 'prettier/prettier': 'off' } },`n]") "a rule block without files: extends the template"

    Write-Host "eslint.config.mjs with an extra generateEslintConfig option"
    $optInfo = Test-Extends 'esopts' ("import { generateEslintConfig } from '@companion-module/tools/eslint/config.mjs'`n`nconst baseConfig = await generateEslintConfig({`n`tenableTypescript: true,`n`tignores: ['dist/**'],`n})`n`nexport default [`n`t...baseConfig,`n`t{ files: ['tests/**/*.ts'], rules: {} },`n]") "an extra option (ignores) extends the template"
    Ok ($optInfo.Count -eq 1 -and $optInfo[0].message -match 'options ignores') "…and the note names the extra option"

    Write-Host "eslint.config.mjs passing an extra option straight to export default"
    $null = Test-Extends 'esoptsdirect' ("import { generateEslintConfig } from '@companion-module/tools/eslint/config.mjs'`n`nexport default generateEslintConfig({`n`tenableTypescript: true,`n`tignores: ['dist/**'],`n})") "export default generateEslintConfig({ …template options, ignores }) extends the template"

    Write-Host "eslint.config.mjs with an extra plugin import"
    $impInfo = Test-Extends 'esimport' ("import { generateEslintConfig } from '@companion-module/tools/eslint/config.mjs'`nimport vitest from '@vitest/eslint-plugin'`n`nconst baseConfig = await generateEslintConfig({`n`tenableTypescript: true,`n})`n`nexport default [`n`t...baseConfig,`n`t{ files: ['tests/**/*.ts'], rules: {} },`n]") "an extra plugin import extends the template"
    Ok ($impInfo.Count -eq 1 -and $impInfo[0].message -match '@vitest/eslint-plugin') "…and the note names the extra import"

    Write-Host "eslint.config.mjs with typescript-eslint disableTypeChecked for vitest.config.ts"
    $null = Test-Extends 'estseslint' ("import { generateEslintConfig } from '@companion-module/tools/eslint/config.mjs'`nimport tseslint from 'typescript-eslint'`n`nconst baseConfig = await generateEslintConfig({`n`tenableTypescript: true,`n})`n`nexport default [`n`t...baseConfig,`n`t{`n`t`tfiles: ['vitest.config.ts'],`n`t`t...tseslint.configs.disableTypeChecked,`n`t},`n`t{ files: ['src/__tests__/**/*.ts'], rules: { 'n/no-unpublished-import': 'off' } },`n]") "the typescript-eslint disableTypeChecked block extends the template"

    Write-Host "eslint.config.mjs with a config placed before the base"
    $null = Test-Extends 'esfirst' ($esHead + "export default [`n`t{ ignores: ['.squad/**'] },`n`t...baseConfig,`n]") "a block before the base config extends the template"

    Write-Host "eslint.config.mjs spreading the generated config straight into the exported array"
    $null = Test-Extends 'esinline' ("import { generateEslintConfig } from '@companion-module/tools/eslint/config.mjs'`n`nexport default [`n`t...(await generateEslintConfig({`n`t`tenableTypescript: true,`n`t`tignores: ['src/register-js-to-ts.mjs'],`n`t})),`n`t{ files: ['**/*.spec.ts'], rules: { '@typescript-eslint/no-floating-promises': 'off' } },`n]") "export default [ ...(await generateEslintConfig({…})), … ] extends the template (astrastudio-onairscreen shape)"

    Write-Host "eslint.config.mjs that changes a template option"
    $rchg = Invoke-Validator (New-EslintModule 'eschanged' ("import { generateEslintConfig } from '@companion-module/tools/eslint/config.mjs'`n`nexport default generateEslintConfig({`n`tenableTypescript: false,`n})")) $esTpl
    $chg = Get-EslintFindings $rchg 'CONFIG-DIFF'
    Ok ($chg.Count -eq 1 -and $chg[0].severity -eq 'Critical' -and $chg[0].message -match "changes the template's generateEslintConfig options") "changing a template option is still a Critical CONFIG-DIFF"

    Write-Host "eslint.config.mjs that drops generateEslintConfig"
    $rnone = Invoke-Validator (New-EslintModule 'esnone' ("import js from '@eslint/js'`n`nexport default [js.configs.recommended]")) $esTpl
    Ok (@(Get-EslintFindings $rnone 'CONFIG-DIFF' | Where-Object { $_.message -match 'template import missing|does not use' }).Count -eq 1) "a config that no longer uses generateEslintConfig is a CONFIG-DIFF"

    Write-Host "eslint.config.mjs that builds the base config but doesn't export it"
    $runused = Invoke-Validator (New-EslintModule 'esunused' ($esHead + "export default [`n`t{ files: ['src/**/*.ts'], rules: {} },`n]")) $esTpl
    Ok (@(Get-EslintFindings $runused 'CONFIG-DIFF' | Where-Object { $_.message -match 'not part of the exported config' }).Count -eq 1) "a generated config left out of the export is a CONFIG-DIFF"

    # Hardening: the extends check must not be satisfiable by tricks that override or drop
    # the template's config while still looking like an extension.
    function Test-NotExtends($name, $text, $pattern, $label) {
        $r = Invoke-Validator (New-EslintModule $name $text) $esTpl
        Ok (@(Get-EslintFindings $r 'CONFIG-DIFF' | Where-Object { $_.message -match $pattern }).Count -eq 1 -and (Get-EslintFindings $r 'ESLINT-EXTENDS').Count -eq 0) $label
    }
    Write-Host "eslint.config.mjs extends-check hardening"
    Test-NotExtends 'esdupkey' ("import { generateEslintConfig } from '@companion-module/tools/eslint/config.mjs'`n`nexport default generateEslintConfig({`n`tenableTypescript: true,`n`tenableTypescript: false,`n})") 'repeat a key' "a repeated option key is a CONFIG-DIFF"
    Test-NotExtends 'esoptspread' ("import { generateEslintConfig } from '@companion-module/tools/eslint/config.mjs'`n`nconst over = { enableTypescript: false }`nexport default generateEslintConfig({`n`tenableTypescript: true,`n`t...over,`n})") 'use a spread' "a spread inside the options is a CONFIG-DIFF"
    Test-NotExtends 'esslice' ("import { generateEslintConfig } from '@companion-module/tools/eslint/config.mjs'`n`nconst baseConfig = await generateEslintConfig({`n`tenableTypescript: true,`n})`n`nexport default [`n`t...baseConfig.slice(0, 0),`n`t{ rules: {} },`n]") 'not part of the exported config' "spreading baseConfig.slice(...) is a CONFIG-DIFF"
    Test-NotExtends 'esinlineslice' ("import { generateEslintConfig } from '@companion-module/tools/eslint/config.mjs'`n`nexport default [`n`t...(await generateEslintConfig({`n`t`tenableTypescript: true,`n`t})).slice(0, 0),`n`t{ rules: {} },`n]") 'neither exported nor assigned' "spreading (await generateEslintConfig(…)).slice(...) is a CONFIG-DIFF"
    Test-NotExtends 'esstring' ("import { generateEslintConfig } from '@companion-module/tools/eslint/config.mjs'`n`nconst note = 'generateEslintConfig({ enableTypescript: true })'`nexport default [{ rules: {} }]") 'does not use' "a generateEslintConfig call inside a string doesn't count"
    Test-NotExtends 'estwice' ("import { generateEslintConfig } from '@companion-module/tools/eslint/config.mjs'`n`nconst a = await generateEslintConfig({`n`tenableTypescript: true,`n})`nconst b = await generateEslintConfig({`n`tenableTypescript: false,`n})`nexport default [...b]") 'more than once' "calling generateEslintConfig twice is a CONFIG-DIFF"

    Write-Host "eslint.config.mjs identical to the template"
    $esSame = New-EslintModule 'essame' $esTplText
    $rsame2 = Invoke-Validator $esSame $esTpl
    Ok ((Get-EslintFindings $rsame2 'CONFIG-DIFF').Count -eq 0 -and (Get-EslintFindings $rsame2 'ESLINT-TEST-SCOPE').Count -eq 0 -and (Get-EslintFindings $rsame2 'ESLINT-EXTENDS').Count -eq 0) "an unchanged eslint config has no finding at all"

    # ── .yarnrc.yml divergences ──────────────────────────────────────────────
    # Compared by parsed key against the *main* template (never the pinned -v1 one),
    # so cosmetics pass but a missing key, conflicting value, or extra key is Critical.
    # Builds an otherwise-clean JS module; callers vary one file at a time. Also reused by
    # the LICENSE cases below via -license.
    function New-YarnrcModule($name, $yarnrc, $baseRange = '~2.0.4', $license = $licenseTpl) {
        $dir = Join-Path $root "companion-module-$name"
        Set-File (Join-Path $dir '.gitattributes')  "* text=auto eol=lf"
        Set-File (Join-Path $dir '.gitignore')      $gitignore
        Set-File (Join-Path $dir '.prettierignore') "package.json`n/LICENSE.md"
        Set-File (Join-Path $dir '.yarnrc.yml')     $yarnrc
        Set-File (Join-Path $dir 'LICENSE')         $license
        Set-File (Join-Path $dir 'yarn.lock')       "# yarn lockfile"
        Set-File (Join-Path $dir 'src/main.js')     "// entry"
        Set-File (Join-Path $dir 'companion/HELP.md') "# $name`n`nThis module controls a device.`nConfigure host and port.`nActions: play, stop.`nFeedbacks: playing state.`nTroubleshooting: check the network."
        Set-File (Join-Path $dir 'package.json') (@"
{
  "name": "$name",
  "version": "1.2.0",
  "main": "src/main.js",
  "scripts": { "format": "prettier -w .", "package": "companion-module-build" },
  "license": "MIT",
  "repository": { "type": "git", "url": "git+https://github.com/bitfocus/companion-module-$name.git" },
  "engines": { "node": "^22.20", "yarn": "^4" },
  "dependencies": { "@companion-module/base": "$baseRange" },
  "devDependencies": { "@companion-module/tools": "^3.0.1", "prettier": "^3.8.3" },
  "prettier": "@companion-module/tools/.prettierrc.json",
  "packageManager": "yarn@4.12.0"
}
"@)
        Set-File (Join-Path $dir 'companion/manifest.json') (@"
{
  "type": "connection",
  "id": "$name",
  "name": "$name",
  "maintainers": [ { "name": "Jane Dev", "email": "jane@example.com" } ],
  "repository": "git+https://github.com/bitfocus/companion-module-$name.git",
  "runtime": { "type": "node22", "api": "nodejs-ipc", "entrypoint": "../src/main.js" },
  "keywords": ["lighting", "osc"]
}
"@)
        return $dir
    }
    function Get-YarnrcFindings($result) {
        return @($result.findings | Where-Object { $_.id -eq 'CONFIG-DIFF' -and $_.file -eq '.yarnrc.yml' })
    }

    Write-Host ".yarnrc.yml — pre-hardening (1-key) file"
    $yOld = Get-YarnrcFindings (Invoke-Validator (New-YarnrcModule 'yarnold' $yarnrcOld) $tpl)
    Ok ($yOld.Count -eq 1 -and $yOld[0].message -match 'Missing template keys:.*enableScripts.*npmMinimalAgeGate.*npmPreapprovedPackages') `
        "flags the old 1-key .yarnrc.yml, naming every missing hardening key"

    Write-Host ".yarnrc.yml — conflicting value"
    $yVal = Get-YarnrcFindings (Invoke-Validator (New-YarnrcModule 'yarnval' ($yarnrcTpl -replace 'enableScripts: false','enableScripts: true')) $tpl)
    Ok ($yVal.Count -eq 1 -and $yVal[0].message -match "Value mismatch:.*enableScripts = 'true' \(template 'false'\)") `
        "flags enableScripts: true as a value mismatch, and nothing else"
    Ok ($yVal.Count -eq 1 -and $yVal[0].message -match 'dependenciesMeta' -and $yVal[0].message -match '"built": true') `
        "enableScripts: true mismatch names the dependenciesMeta built: true allow-list as the fix"

    Write-Host ".yarnrc.yml — extra key"
    $yExtra = Get-YarnrcFindings (Invoke-Validator (New-YarnrcModule 'yarnextra' "$yarnrcTpl`nyarnPath: .yarn/releases/yarn-4.10.3.cjs") $tpl)
    Ok ($yExtra.Count -eq 1 -and $yExtra[0].message -match 'Extra keys not in template: yarnPath') `
        "flags a key the template does not have (yarnPath)"

    # ── v1 modules are judged against the main template's .yarnrc.yml ────────
    # Bitfocus only updates .yarnrc.yml on main; the -v1 template is pinned to an older
    # commit that still carries the 1-key file. A v1 module shipping the current hardened
    # file must NOT be flagged (regression: panasonic-cameras v1.3.0).
    $tplV1 = Join-Path $root 'companion-module-template-js-v1'
    Copy-Item -Recurse -Force $tpl $tplV1
    Set-File (Join-Path $tplV1 '.yarnrc.yml') $yarnrcOld

    Write-Host "v1 module shipping the current (main) .yarnrc.yml"
    $v1New = Get-YarnrcFindings (Invoke-Validator (New-YarnrcModule 'yarnv1new' $yarnrcTpl '~1.14.0') $tplV1)
    Ok ($v1New.Count -eq 0) "does not flag a v1 module carrying the main template's hardened .yarnrc.yml"

    Write-Host "v1 module still on the pinned v1 template's .yarnrc.yml"
    $v1Old = Get-YarnrcFindings (Invoke-Validator (New-YarnrcModule 'yarnv1old' $yarnrcOld '~1.14.0') $tplV1)
    Ok ($v1Old.Count -eq 1 -and $v1Old[0].message -match 'Missing template keys') `
        "judges v1 modules against the main template's yarnrc, not the pinned -v1 copy"

    # ── LICENSE must carry the template's licence text ───────────────────────
    # The copyright line belongs to the module author (MIT: you never replace the holder; the
    # year is when the module was created), so it is not compared. Changed licence text is High.
    function Get-LicenseFindings($result) {
        return @($result.findings | Where-Object { $_.id -eq 'LICENSE-DIFF' })
    }

    Write-Host "LICENSE — matches the template"
    $lOk = Get-LicenseFindings (Invoke-Validator (New-YarnrcModule 'licok' $yarnrcTpl) $tpl)
    Ok ($lOk.Count -eq 0) "does not flag a LICENSE identical to the template"

    Write-Host "LICENSE — copyright line differs only"
    $lCopy = Get-LicenseFindings (Invoke-Validator (New-YarnrcModule 'liccopy' $yarnrcTpl '~2.0.4' $licenseCopyright) $tpl)
    Ok ($lCopy.Count -eq 0) "does not flag the author's own copyright holder and year"

    Write-Host "LICENSE — 'The MIT License' title"
    $lThe = Get-LicenseFindings (Invoke-Validator (New-YarnrcModule 'licthe' $yarnrcTpl '~2.0.4' $licenseTheMit) $tpl)
    Ok ($lThe.Count -eq 0) "does not flag the 'The MIT License' spelling of the title"

    Write-Host "LICENSE — same text, wrapped differently"
    $lWrap = Get-LicenseFindings (Invoke-Validator (New-YarnrcModule 'licwrap' $yarnrcTpl '~2.0.4' $licenseRewrapped) $tpl)
    Ok ($lWrap.Count -eq 0) "does not flag the same licence text wrapped at different line breaks"

    Write-Host "LICENSE — licence text changed"
    $lText = Get-LicenseFindings (Invoke-Validator (New-YarnrcModule 'lictext' $yarnrcTpl '~2.0.4' $licenseBody) $tpl)
    Ok ($lText.Count -eq 1 -and $lText[0].severity -eq 'High') "flags changed licence text at High"
    Ok ($lText.Count -eq 1 -and $lText[0].message -match "found 'for a fee,") "names the first differing words"

    Write-Host "LICENSE — licence text missing"
    $lShort = Get-LicenseFindings (Invoke-Validator (New-YarnrcModule 'licshort' $yarnrcTpl '~2.0.4' $licenseShort) $tpl)
    Ok ($lShort.Count -eq 1 -and $lShort[0].message -match '<missing>') `
        "flags a truncated LICENSE and reports the missing text"

    Write-Host "LICENSE — CRLF line endings, same text"
    $lCrlf = Get-LicenseFindings (Invoke-Validator (New-YarnrcModule 'liccrlf' $yarnrcTpl '~2.0.4' ($licenseTpl -replace "`n", "`r`n")) $tpl)
    Ok ($lCrlf.Count -eq 0) "does not flag a CRLF checkout of the correct LICENSE text"

    Write-Host ".gitattributes — comment lines added around the template rule"
    Set-File (Join-Path $good '.gitattributes') "# Normalize line endings: store as LF in the repo.`n# Keeps prettier from flagging CRLF on Windows checkouts.`n* text=auto eol=lf"
    $ga1 = Invoke-Validator $good $tpl
    Ok ((Find-Findings $ga1 'CONFIG-DIFF' '.gitattributes').Count -eq 0) "comment-only additions to .gitattributes are not reported"
    Set-File (Join-Path $good '.gitattributes') "# line endings`n* text=auto eol=lf`n*.png binary`n*.companionconfig binary"
    $ga3 = Invoke-Validator $good $tpl
    Ok ((Find-Findings $ga3 'CONFIG-DIFF' '.gitattributes').Count -eq 0) "extra '<pattern> binary' rules are not reported"
    Set-File (Join-Path $good '.gitattributes') "# line endings`n* text=auto eol=lf`n*.js eol=crlf"
    $ga2 = Invoke-Validator $good $tpl
    Ok ((Find-Findings $ga2 'CONFIG-DIFF' '.gitattributes').Count -eq 1) "…but any other extra rule still is"
    Set-File (Join-Path $good '.gitattributes') "*.png binary"
    $ga4 = Invoke-Validator $good $tpl
    Ok ((Find-Findings $ga4 'CONFIG-DIFF' '.gitattributes').Count -eq 1) "…and binary rules don't excuse a missing template rule"
    Set-File (Join-Path $good '.gitattributes') "* text=auto eol=lf"

    Write-Host "Manifest — empty maintainer email"
    $goodMan = Join-Path $good 'companion/manifest.json'
    $goodManText = Get-Content -Raw $goodMan
    Set-File $goodMan ($goodManText -replace '"jane@example\.com"', '""')
    Ok ((Find-Findings (Invoke-Validator $good $tpl) 'MAN-PLACEHOLDER' $null).Count -eq 0) "an empty maintainer email is not a placeholder (a contact is not required)"
    Set-File $goodMan ($goodManText -replace '"jane@example\.com"', '"Your email"')
    Ok ((Find-Findings (Invoke-Validator $good $tpl) 'MAN-PLACEHOLDER' $null).Count -eq 1) "…but the template's 'Your email' placeholder still is"
    Set-File $goodMan $goodManText

    Write-Host "Manifest — legacyIds on a module that has never been published"
    Set-File $goodMan ($goodManText -replace '"maintainers"', '"legacyIds": [ "old-id" ], "maintainers"')
    $li = Find-Findings (Invoke-ValidatorArgs $good $tpl @('-NewModule')).Result 'MAN-LEGACYIDS' $null
    Ok ($li.Count -eq 1 -and $li[0].severity -eq 'High')      "a new module with a legacy id is a High MAN-LEGACYIDS"
    Ok ((Find-Findings (Invoke-Validator $good $tpl) 'MAN-LEGACYIDS' $null).Count -eq 0) "…but an update may list the ids it replaces"
    Set-File $goodMan ($goodManText -replace '"maintainers"', '"legacyIds": [], "maintainers"')
    Ok ((Find-Findings (Invoke-ValidatorArgs $good $tpl @('-NewModule')).Result 'MAN-LEGACYIDS' $null).Count -eq 0) "…and an empty legacyIds is clean"
    Set-File $goodMan $goodManText

    Write-Host ".prettierignore — extra entries only"
    Set-File (Join-Path $good '.prettierignore') "package.json`n/LICENSE.md`n# generated`nsrc/generated.ts"
    $pi1 = Find-Findings (Invoke-Validator $good $tpl) 'CONFIG-DIFF' '.prettierignore'
    Ok ($pi1.Count -eq 1 -and $pi1[0].message -match 'Extra entries not in template: src/generated\.ts') `
        "lists the extra entries so the reviewer can drop it when they are generated files"
    Set-File (Join-Path $good '.prettierignore') "package.json`n/LICENSE"
    $pi2 = Find-Findings (Invoke-Validator $good $tpl) 'CONFIG-DIFF' '.prettierignore'
    Ok ($pi2.Count -eq 1 -and $pi2[0].message -notmatch 'Extra entries') "a changed template entry is a plain CONFIG-DIFF"
    Set-File (Join-Path $good '.prettierignore') "# keep prettier off these`npackage.json`n/LICENSE.md"
    $pi3 = Find-Findings (Invoke-Validator $good $tpl) 'CONFIG-DIFF' '.prettierignore'
    Ok ($pi3.Count -eq 0) "comment-only additions to .prettierignore are not reported"
    Set-File (Join-Path $good '.prettierignore') "package.json`n/LICENSE.md"

    # ── BAD module ───────────────────────────────────────────────────────────
    $bad = Join-Path $root 'companion-module-bar'
    Set-File (Join-Path $bad '.gitattributes')  "* text=auto"            # CONFIG-DIFF
    Set-File (Join-Path $bad '.gitignore')      "node_modules/`npackage-lock.json`n/pkg`n/*.tgz`nDEBUG-*"  # drops /.yarn → CONFIG-DIFF (.gitignore)
    # .prettierignore intentionally missing                              # FILE-MISSING
    Set-File (Join-Path $bad '.yarnrc.yml')      $yarnrcTpl
    Set-File (Join-Path $bad 'LICENSE')          $licenseBody            # LICENSE-DIFF (body text)
    Set-File (Join-Path $bad 'yarn.lock')        "# yarn lockfile"
    Set-File (Join-Path $bad 'src/main.js')      "// entry"
    Set-File (Join-Path $bad 'main.js')          "// stray root source"  # SRC-AT-ROOT
    Set-File (Join-Path $bad 'package-lock.json') "{}"                   # NPM-LOCK
    Set-File (Join-Path $bad 'companion/HELP.md') "## Your module"       # HELP-STUB
    Set-File (Join-Path $bad 'node_modules/dep/index.js') "x"           # GITIGNORED-COMMITTED
    Set-File (Join-Path $bad 'package.json') (@'
{
  "name": "bar",
  "version": "1.2.0",
  "main": "src/missing.js",
  "scripts": { "format": "prettier -w ." },
  "license": "MIT",
  "repository": { "type": "git", "url": "git+https://github.com/someone/companion-module-bar.git" },
  "dependencies": { "@companion-module/base": "~2.0.4" },
  "devDependencies": { "@companion-module/tools": "^3.0.1" },
  "prettier": "@companion-module/tools/.prettierrc.json",
  "packageManager": "npm@9"
}
'@)
    Set-File (Join-Path $bad 'companion/manifest.json') (@'
{
  "id": "bar",
  "name": "bar-module",
  "maintainers": [ { "name": "Your name", "email": "Your email" } ],
  "repository": "git+https://github.com/someone/companion-module-bar.git",
  "runtime": { "type": "node22", "api": "nodejs-ipc", "entrypoint": "../src/alsogone.js" },
  "keywords": ["companion", "bar"]
}
'@)
    & git -C $bad init -q 2>$null
    & git -C $bad add -f node_modules/dep/index.js 2>$null

    Write-Host "BAD module"
    $b = Invoke-Validator $bad $tpl
    $ids = @($b.findings | ForEach-Object { $_.id })
    Ok ($ids -contains 'CONFIG-DIFF')          "flags .gitattributes config diff"
    Ok (@($b.findings | Where-Object { $_.id -eq 'CONFIG-DIFF' -and $_.file -eq '.gitignore' }).Count -gt 0) "flags .gitignore missing a template entry"
    Ok ($ids -contains 'FILE-MISSING')         "flags missing .prettierignore"
    Ok ($ids -contains 'NPM-LOCK')             "flags package-lock.json"
    Ok ($ids -contains 'SRC-AT-ROOT')          "flags source file at module root"
    $badLicense = @($b.findings | Where-Object { $_.id -eq 'LICENSE-DIFF' })
    Ok ($badLicense.Count -eq 1)                       "flags a LICENSE whose body text differs from the template"
    Ok ($badLicense[0].severity -eq 'High')            "reports LICENSE-DIFF at High, not Critical"
    Ok (-not ($ids -contains 'LICENSE-PLACEHOLDER'))   "no longer emits LICENSE-PLACEHOLDER (exact match subsumes it)"
    Ok ($ids -contains 'PKG-MAIN')             "flags main referencing a non-existent file"
    Ok ($ids -contains 'ENTRY-MISMATCH')       "flags main/entrypoint resolving to different files"
    Ok ($ids -contains 'PKG-REPO')             "flags wrong repository.url"
    Ok ($ids -contains 'PKG-FIELD')            "flags missing engines (template-derived)"
    Ok ($ids -contains 'PKG-YARN')             "flags non-yarn4 packageManager"
    Ok ($ids -contains 'PKG-SCRIPT')           "flags missing package script (template-derived)"
    Ok ($ids -contains 'PKG-DEVDEP')           "flags missing devDependency (template-derived)"
    # The fixture is deliberately id "bar" / name "bar-module": manifest `name` is the
    # human-facing name and may differ from the slug `id`, so this must NOT be flagged.
    Ok (-not ($ids -contains 'MAN-IDNAME'))    "does not flag manifest id != name (name is human-facing, not the slug)"
    Ok ($ids -contains 'MAN-PLACEHOLDER')      "flags placeholder maintainer"
    Ok ($ids -contains 'MAN-KEYWORD')          "flags banned keyword 'companion'"
    $kw = @($b.findings | Where-Object { $_.id -eq 'MAN-KEYWORD' })
    Ok ($kw.Count -eq 1 -and $kw[0].message -match "'companion'") "does not flag a keyword that repeats the module id ('bar')"
    Ok ($ids -contains 'MAN-TYPE')             "flags missing manifest type (template has it)"
    Ok ($ids -contains 'MAN-RUNTIME')          "flags runtime.entrypoint referencing a non-existent file"
    Ok ($ids -contains 'HELP-STUB')            "flags HELP.md stub"
    Ok ($ids -contains 'GITIGNORED-COMMITTED') "flags committed node_modules"
    Ok ($b.counts.critical -gt 0)              "reports critical count > 0"
    Ok ($null -ne $b.counts.info)              "counts now carries an info bucket"

    # ── Everything must be in English (NOT-ENGLISH) ──────────────────────────────
    Write-Host "Everything in English"
    $cl = Join-Path $root 'companion-module-notenglish'
    Copy-Item -Recurse -Force $good $cl
    Set-File (Join-Path $cl 'src/a.js') "// 设备通道编号为 0 起始`nconst x = 1 // 读`n/* Δt in µs, Ω */`nconst s = '读 PGM 当前信号源'`n"
    Set-File (Join-Path $cl 'src/b.ts') "/**`n * Сброс соединения`n * English line`n */`nexport const y = 2`n"
    Set-File (Join-Path $cl 'src/c.js') "// Verbindung herstellen (German is for the compliance reviewer)`nexport const z = 3`n"
    Set-File (Join-Path $cl 'README.md') "# Foo`n`n中文说明`nEnglish text`n"
    Set-File (Join-Path $cl 'companion/HELP.md') ((Get-Content -Raw (Join-Path $good 'companion/HELP.md')) + "`nСправка по модулю`n")
    Set-File (Join-Path $cl 'tests/sort.test.ts') "// Тест сортировки`nconst label = 'Другое'`n"
    Set-File (Join-Path $cl 'package.json') ((Get-Content -Raw (Join-Path $good 'package.json')) -replace '"license"', "`"author`": `"张三`",`n  `"license`"")
    Set-File (Join-Path $cl 'node_modules/dep/index.js') "// 中文注释"
    $clr = Invoke-Validator $cl $tpl
    $clf = Find-Findings $clr 'NOT-ENGLISH' $null
    $clm = if ($clf.Count -eq 1) { $clf[0].message } else { '' }
    Ok ($clf.Count -eq 1 -and $clf[0].severity -eq 'High')        "non-English text is one High NOT-ENGLISH finding"
    Ok ($clm -match 'src/a\.js \(3 lines: 1-2, 4\)')           "…comments and strings count, a single CJK character counts, Greek letters do not"
    Ok ($clm -match 'src/b\.ts \(1 line: 2\)')                 "…lines inside a block comment are numbered one by one"
    Ok ($clm -match 'README\.md \(1 line: 3\)')                "…README.md is checked"
    Ok ($clm -match 'companion/HELP\.md \(1 line: ')            "…companion/HELP.md is checked"
    Ok ($clm -match 'tests/sort\.test\.ts \(1 line: 1\)')     "…test files are checked for comments only (non-English test data is fine)"
    Ok ($clm -notmatch 'c\.js|node_modules|package\.json')      "…Latin-script text, node_modules and the author's name are not flagged"
    Ok ($clm -match '7 lines are')                                "…with the total line count"
    Ok ((Find-Findings (Invoke-Validator $good $tpl) 'NOT-ENGLISH' $null).Count -eq 0) "an English-only module has no NOT-ENGLISH"

    # ── Commit messages should be in English (COMMIT-LANGUAGE note) ──────────────
    Write-Host "Commit messages in English"
    $cm = Join-Path $root 'companion-module-commitlang'
    Copy-Item -Recurse -Force $good $cm
    & git -C $cm init -q 2>$null | Out-Null
    Git-Q $cm @('add', '-A'); Git-Q $cm @('commit', '-q', '-m', 'Initial commit'); Git-Q $cm @('tag', 'v1.0.0')
    Set-File (Join-Path $cm 'src/x.js') "export const a = 1"
    Git-Q $cm @('add', '-A'); Git-Q $cm @('commit', '-q', '-m', '添加新功能')
    Set-File (Join-Path $cm 'src/y.js') "export const b = 2"
    Git-Q $cm @('add', '-A'); Git-Q $cm @('commit', '-q', '-m', 'Add y')
    $cmf = Find-Findings (Invoke-Validator $cm $tpl) 'COMMIT-LANGUAGE' $null
    Ok ($cmf.Count -eq 1 -and $cmf[0].severity -eq 'Info')                      "a non-English commit message is one Info COMMIT-LANGUAGE note"
    Ok ($cmf.Count -eq 1 -and $cmf[0].message -match '^1 of 2 commit messages since v1\.0\.0') "…counting only the commits since the previous tag"
    Ok ($cmf.Count -eq 1 -and $cmf[0].message -match '添加新功能')               "…quoting an example"

    # ── Freshness: the template clone must not be behind upstream ─────────────
    # Every fixture above passes a non-git -TemplateDir and expects silence; these build a
    # real (local) upstream + clone pair so the gate can be exercised without a network.
    $fresh = Join-Path $root 'freshness'
    $upstream = Join-Path $fresh 'upstream'
    Copy-Item -Recurse -Force $tpl $upstream
    New-GitTemplate $upstream | Out-Null
    $clone = New-TemplateClone $upstream (Join-Path $fresh 'clone')

    Write-Host "Template freshness — clone matches upstream"
    $f1 = (Invoke-ValidatorArgs $good $clone @()).Result
    Ok ($f1.templateFreshness.status -eq 'fresh')            "reports status 'fresh' when the clone matches origin/main"
    Ok ((Find-Findings $f1 'TEMPLATE-STALE' $null).Count -eq 0) "raises no TEMPLATE-STALE for an up-to-date clone"
    Ok ($f1.templateRevision.shortSha -eq (& git -C $clone rev-parse --short HEAD)) "records the exact template revision it judged against"
    Ok ($null -ne $f1.templateRevision.committedAt)          "records the template's commit date"

    Write-Host "Template freshness — upstream has moved on"
    Add-UpstreamCommit $upstream 'NEWFILE.md' "upstream moved"
    $f2r = Invoke-ValidatorArgs $good $clone @()
    $f2  = $f2r.Result
    $stale = Find-Findings $f2 'TEMPLATE-STALE' $null
    Ok ($f2.templateFreshness.status -eq 'stale')   "reports status 'stale' once upstream is ahead"
    Ok ($stale.Count -eq 1)                          "raises exactly one TEMPLATE-STALE"
    Ok ($stale.Count -eq 1 -and $stale[0].severity -eq 'Critical') "TEMPLATE-STALE is Critical (blocking)"
    Ok ($stale.Count -eq 1 -and $stale[0].message -match 'update-templates\.ps1') "the message names the refresh command"
    Ok ($stale.Count -eq 1 -and $stale[0].message -match [regex]::Escape((& git -C $clone rev-parse --short HEAD))) "the message carries the local short sha"
    Ok ($f2r.ExitCode -eq 3)                         "exits 3 on a stale template, distinct from 1 (module defects)"

    Write-Host "Template freshness — opt-outs"
    $f3 = (Invoke-ValidatorArgs $good $clone @('-SkipTemplateFreshness')).Result
    Ok ($f3.templateFreshness.status -eq 'skipped')             "-SkipTemplateFreshness reports 'skipped'"
    Ok ((Find-Findings $f3 'TEMPLATE-STALE' $null).Count -eq 0) "-SkipTemplateFreshness silences TEMPLATE-STALE"
    $prevSkip = $env:COMPANION_SKIP_TEMPLATE_FRESHNESS
    $env:COMPANION_SKIP_TEMPLATE_FRESHNESS = '1'
    $f4 = (Invoke-ValidatorArgs $good $clone @()).Result
    $env:COMPANION_SKIP_TEMPLATE_FRESHNESS = $prevSkip
    Ok ($f4.templateFreshness.status -eq 'skipped')             "COMPANION_SKIP_TEMPLATE_FRESHNESS=1 also opts out"

    Write-Host "Template freshness — unreachable upstream"
    $unreachable = New-TemplateClone $upstream (Join-Path $fresh 'unreachable')
    Git-Q $unreachable @('remote', 'set-url', 'origin', (Join-Path $fresh 'no-such-repo'))
    $f5 = (Invoke-ValidatorArgs $good $unreachable @()).Result
    Ok ($f5.templateFreshness.status -eq 'unverified')              "an unreachable origin reports 'unverified', not 'fresh'"
    Ok ((Find-Findings $f5 'TEMPLATE-UNVERIFIED' $null).Count -eq 1) "raises TEMPLATE-UNVERIFIED"
    Ok ((Find-Findings $f5 'TEMPLATE-STALE' $null).Count -eq 0)      "does not also claim the clone is stale"

    Write-Host "Template freshness — pinned (detached) clone is exempt"
    $pinned = New-TemplateClone $upstream (Join-Path $fresh 'pinned')
    Git-Q $pinned @('checkout', '-q', '--detach', 'HEAD~1')
    $f6 = (Invoke-ValidatorArgs $good $pinned @()).Result
    $f6pin = @($f6.templateFreshness.checks | Where-Object { $_.leaf -eq 'pinned' })
    Ok ($f6pin.Count -eq 1 -and $f6pin[0].status -eq 'pinned')  "a detached clone reports 'pinned' even when its parent moved"
    Ok ((Find-Findings $f6 'TEMPLATE-STALE' $null).Count -eq 0) "a pinned clone (the -v1 case) is never flagged stale"

    # The production v1 shape: the pinned "-v1" clone is created FROM the v2 clone, and the
    # v2 clone is the thing that can fall behind GitHub. Pinning the child must not hide a
    # stale parent — the parent supplies the .yarnrc.yml expectations for v1 modules.
    Write-Host "Template freshness — pinned clone with a stale parent"
    $parent = New-TemplateClone $upstream (Join-Path $fresh 'parent')
    Git-Q $parent @('checkout', '-q', '-B', 'main')
    $child  = New-TemplateClone $parent (Join-Path $fresh 'child')
    Git-Q $child @('checkout', '-q', '--detach', 'HEAD')
    Add-UpstreamCommit $upstream 'ANOTHER.md' "upstream moved again"
    $f6b = (Invoke-ValidatorArgs $good $child @()).Result
    $f6bStale = Find-Findings $f6b 'TEMPLATE-STALE' $null
    Ok ($f6bStale.Count -eq 1 -and $f6bStale[0].file -eq 'parent') "a stale parent is caught through the pinned child's local origin"
    Ok ($f6b.templateFreshness.status -eq 'stale')                 "…and the overall status is stale, so the review still aborts"

    # The validator runs twice per review (once nested in module-facts.ps1, once from the
    # orchestrator), so the remote lookup is cached to keep a transient network blip from
    # becoming a blocking TEMPLATE-UNVERIFIED. Only the REMOTE side is cached — the local sha
    # is always read fresh, which is what makes a just-refreshed clone read 'fresh' at once.
    Write-Host "Template freshness — remote lookup is cached"
    $cacheDir = Join-Path $root 'cachehome'
    New-Item -ItemType Directory -Path $cacheDir -Force | Out-Null
    $prevTmp = $env:TMPDIR
    $env:TMPDIR = $cacheDir
    $env:COMPANION_TEMPLATE_FRESHNESS_TTL = '600'
    $cacheClone = New-TemplateClone $upstream (Join-Path $fresh 'cached')
    $c1 = (Invoke-ValidatorArgs $good $cacheClone @()).Result
    $c2 = (Invoke-ValidatorArgs $good $cacheClone @()).Result
    $env:COMPANION_TEMPLATE_FRESHNESS_TTL = '0'
    $env:TMPDIR = $prevTmp
    Ok ($c1.templateFreshness.checks[0].cached -eq $false) "the first lookup goes to the remote"
    Ok ($c2.templateFreshness.checks[0].cached -eq $true)  "a second lookup within the TTL is served from cache"
    Ok ($c2.templateFreshness.status -eq $c1.templateFreshness.status) "the cached lookup reaches the same verdict"

    Write-Host "Template freshness — non-git fixture template"
    Ok ($g.templateFreshness.status -eq 'unmanaged')            "an explicitly-passed non-git template stays silent (regression guard)"
    Ok ((Find-Findings $g 'TEMPLATE-UNVERIFIED' $null).Count -eq 0) "…and raises no TEMPLATE-UNVERIFIED"

    # ── Derived compared-file set ─────────────────────────────────────────────
    # Which files get compared comes from the template's own tracked files, so a file added
    # upstream is compared automatically. These fixtures add files to the *template* and
    # assert the module is judged against them.
    Write-Host "Derived file set — a file the template tracks but the module lacks"
    $dtpl = Join-Path $root 'derived-tpl'
    Copy-Item -Recurse -Force $tpl $dtpl
    Set-File (Join-Path $dtpl '.github/workflows/node.yaml')  "name: node`njobs: {}"
    Set-File (Join-Path $dtpl '.github/workflows/checks.yaml') "name: checks`njobs: {}"
    Set-File (Join-Path $dtpl 'README.md')                     "# Template readme"
    Set-File (Join-Path $dtpl 'src/main.js')                   "// template entry"
    Set-File (Join-Path $dtpl 'logo.png')                      "PNGDATA-template"

    $d1 = Invoke-Validator $good $dtpl
    $miss = Find-Findings $d1 'FILE-MISSING' '.github/workflows/node.yaml'
    Ok ($miss.Count -eq 1)                                        "a template-tracked file missing from the module is reported"
    Ok ($miss.Count -eq 1 -and $miss[0].severity -eq 'Medium')     "a missing .github workflow stays Medium"
    Ok ((Find-Findings $d1 'CONFIG-DIFF' '.github/workflows/node.yaml').Count -eq 0) "a missing file is not ALSO reported as a content diff"

    Write-Host "Derived file set — module-owned files are never compared"
    Set-File (Join-Path $good 'README.md')  "# Foo readme, quite different"
    Set-File (Join-Path $good 'logo.png')   "PNGDATA-module-different"
    $d2 = Invoke-Validator $good $dtpl
    Ok ((Find-Findings $d2 'CONFIG-DIFF' 'README.md').Count -eq 0)   "README.md is module-owned and never diffed"
    Ok ((Find-Findings $d2 'CONFIG-DIFF' 'src/main.js').Count -eq 0) "src/** is module-owned and never diffed"
    Ok ((Find-Findings $d2 'CONFIG-DIFF' 'logo.png').Count -eq 0)    "binaries are skipped, not line-diffed"
    Ok ((Find-Findings $d2 'CONFIG-DIFF' 'LICENSE').Count -eq 0)     "LICENSE stays with its own LICENSE-DIFF rule"
    Ok ((Find-Findings $d2 'CONFIG-DIFF' 'package.json').Count -eq 0) "package.json stays with the PKG-* rules"

    Write-Host "Derived file set — a differing .github file is a content diff"
    Set-File (Join-Path $good '.github/workflows/node.yaml')  "name: node`njobs: { build: {} }"
    Set-File (Join-Path $good '.github/workflows/checks.yaml') "name: checks`njobs: {}"
    $d3 = Invoke-Validator $good $dtpl
    $diff = Find-Findings $d3 'CONFIG-DIFF' '.github/workflows/node.yaml'
    Ok ($diff.Count -eq 1)                                     "a diverging .github workflow is reported"
    Ok ($diff.Count -eq 1 -and $diff[0].severity -eq 'High')   "…at High: a .github file the module has must match"
    Ok ($d3.counts.critical -eq 0)                             "…so it doesn't raise the critical count"
    Ok ((Find-Findings $d3 'FILE-MISSING' '.github/workflows/node.yaml').Count -eq 0) "…and not also as missing"
    Ok ((Find-Findings $d3 'CONFIG-DIFF' '.github/workflows/checks.yaml').Count -eq 0) "an identical .github workflow is not flagged"

    Write-Host "Derived file set — a .github workflow that is only re-indented"
    Set-File (Join-Path $dtpl '.github/workflows/indent.yaml') "name: indent`non:`n  push:`njobs:`n  check:`n    runs-on: ubuntu-latest"
    Set-File (Join-Path $good '.github/workflows/indent.yaml') "name: indent`non:`n    push:`njobs:`n    check:`n        runs-on: ubuntu-latest"
    $d3b = Invoke-Validator $good $dtpl
    Ok ((Find-Findings $d3b 'CONFIG-DIFF' '.github/workflows/indent.yaml').Count -eq 0) "indentation-only differences in .github are not reported"
    Set-File (Join-Path $good '.github/workflows/indent.yaml') "name: indent`non:`n    push:`njobs:`n    check:`n        runs-on: windows-latest"
    $d3c = Invoke-Validator $good $dtpl
    Ok ((Find-Findings $d3c 'CONFIG-DIFF' '.github/workflows/indent.yaml').Count -eq 1) "…but a real change alongside the re-indent still is"
    Remove-Item -Force (Join-Path $good '.github/workflows/indent.yaml'), (Join-Path $dtpl '.github/workflows/indent.yaml')

    Write-Host "CI workflows — the upload-artifact customisation in companion-module-checks.yaml"
    $checksTpl = "name: Companion Module Checks`njobs:`n  check:`n    uses: bitfocus/actions/.github/workflows/module-checks.yaml@main`n    # with:`n    #   upload-artifact: true # uncomment this to upload the built package"
    Set-File (Join-Path $dtpl '.github/workflows/companion-module-checks.yaml') $checksTpl
    Set-File (Join-Path $dtpl '.github/ISSUE_TEMPLATE/bug.md') "name: bug"
    Set-File (Join-Path $good '.github/workflows/node.yaml') "name: node`njobs: {}"
    Set-File (Join-Path $good '.github/ISSUE_TEMPLATE/bug.md') "name: bug report"
    Set-File (Join-Path $good '.github/workflows/companion-module-checks.yaml') "name: Companion Module Checks`njobs:`n  check:`n    uses: bitfocus/actions/.github/workflows/module-checks.yaml@main`n    with:`n      upload-artifact: true"
    $d5 = Invoke-Validator $good $dtpl
    Ok ((Find-Findings $d5 'CONFIG-DIFF' '.github/workflows/companion-module-checks.yaml').Count -eq 0) "enabling upload-artifact is the accepted customisation"
    $it = Find-Findings $d5 'CONFIG-DIFF' '.github/ISSUE_TEMPLATE/bug.md'
    Ok ($it.Count -eq 0)                                      "issue templates are the maintainer's to customise: a different one is not reported"
    Remove-Item -Force (Join-Path $good '.github/ISSUE_TEMPLATE/bug.md')
    $d5m = Invoke-Validator $good $dtpl
    Ok ((Find-Findings $d5m 'FILE-MISSING' '.github/ISSUE_TEMPLATE/bug.md').Count -eq 0) "…and a missing issue template is not reported either"
    Set-File (Join-Path $good '.github/ISSUE_TEMPLATE/bug.md') "name: bug report"

    Set-File (Join-Path $good '.github/workflows/companion-module-checks.yaml') $checksTpl
    $d6 = Invoke-Validator $good $dtpl
    Ok ((Find-Findings $d6 'CONFIG-DIFF' '.github/workflows/companion-module-checks.yaml').Count -eq 0) "the template's commented-out form is clean too"

    Set-File (Join-Path $good '.github/workflows/companion-module-checks.yaml') "name: Companion Module Checks`njobs:`n  check:`n    uses: bitfocus/actions/.github/workflows/module-checks.yaml@main`n    with:`n      upload-artifact: true`n      prerelease: true"
    $d7 = Invoke-Validator $good $dtpl
    $wx = Find-Findings $d7 'CONFIG-DIFF' '.github/workflows/companion-module-checks.yaml'
    Ok ($wx.Count -eq 1 -and $wx[0].severity -eq 'High')      "any other with: input is still a CONFIG-DIFF (High)"

    Set-File (Join-Path $good '.github/workflows/companion-module-checks.yaml') "name: Companion Module Checks`njobs:`n  check:`n    uses: bitfocus/actions/.github/workflows/module-checks.yaml@v1`n    with:`n      upload-artifact: true"
    $d8 = Invoke-Validator $good $dtpl
    Ok ((Find-Findings $d8 'CONFIG-DIFF' '.github/workflows/companion-module-checks.yaml').Count -eq 1) "upload-artifact doesn't excuse another change in the file"
    Remove-Item -Recurse -Force (Join-Path $good '.github/ISSUE_TEMPLATE'), (Join-Path $good '.github/workflows/companion-module-checks.yaml')
    Remove-Item -Recurse -Force (Join-Path $dtpl '.github/ISSUE_TEMPLATE'), (Join-Path $dtpl '.github/workflows/companion-module-checks.yaml')

    Write-Host "CI workflows — comments and the template's optional test job"
    $nodeTpl = "name: CI`njobs:`n  lint:`n    runs-on: ubuntu-latest # pinned runner`n    steps:`n      - run: yarn lint`n`n  # Uncomment this to enable running unit tests`n  # test:`n  #   runs-on: ubuntu-latest`n  #   steps:`n  #     - run: yarn test"
    Set-File (Join-Path $dtpl '.github/workflows/node.yaml') $nodeTpl
    Set-File (Join-Path $good '.github/workflows/node.yaml') "name: CI`njobs:`n  lint:`n    runs-on: ubuntu-latest`n    steps:`n      - run: yarn lint"
    Ok ((Find-Findings (Invoke-Validator $good $dtpl) 'CONFIG-DIFF' '.github/workflows/node.yaml').Count -eq 0) `
        "removing the template's comments (and the commented-out test job) is not reported"
    Set-File (Join-Path $good '.github/workflows/node.yaml') "name: CI`n# our CI`njobs:`n  lint:`n    runs-on: ubuntu-latest`n    steps:`n      - run: yarn lint`n`n  test:`n    runs-on: ubuntu-latest`n    steps:`n      - run: yarn test"
    Ok ((Find-Findings (Invoke-Validator $good $dtpl) 'CONFIG-DIFF' '.github/workflows/node.yaml').Count -eq 0) `
        "enabling the template's commented-out test job is not reported"
    Set-File (Join-Path $good '.github/workflows/node.yaml') "name: CI`njobs:`n  lint:`n    runs-on: ubuntu-latest`n    steps:`n      - run: yarn lint`n`n  test:`n    runs-on: ubuntu-latest`n    steps:`n      - run: yarn test --coverage"
    $wt = Find-Findings (Invoke-Validator $good $dtpl) 'CONFIG-DIFF' '.github/workflows/node.yaml'
    Ok ($wt.Count -eq 1 -and $wt[0].severity -eq 'High') "…but a test job that differs from the template's is still reported"
    Set-File (Join-Path $good '.github/workflows/node.yaml') "name: CI`njobs:`n  lint:`n    runs-on: windows-latest`n    steps:`n      - run: yarn lint"
    Ok ((Find-Findings (Invoke-Validator $good $dtpl) 'CONFIG-DIFF' '.github/workflows/node.yaml').Count -eq 1) `
        "…and so is a change to a line that runs"
    Set-File (Join-Path $good '.github/workflows/node.yaml') "name: CI`njobs:`n  lint:`n    # Note: lint runs on every push, see the README.`n    # keep this job first: later jobs depend on it`n    runs-on: ubuntu-latest`n    steps:`n      - run: yarn lint"
    Ok ((Find-Findings (Invoke-Validator $good $dtpl) 'CONFIG-DIFF' '.github/workflows/node.yaml').Count -eq 0) `
        "prose comments added by the module are not reported"
    Set-File (Join-Path $good '.github/workflows/node.yaml') "name: CI`njobs:`n  lint:`n    runs-on: ubuntu-latest`n    steps:`n      - run: yarn lint`n      # - run: yarn build"
    $wc = Find-Findings (Invoke-Validator $good $dtpl) 'CONFIG-DIFF' '.github/workflows/node.yaml'
    Ok ($wc.Count -eq 1 -and $wc[0].message -match 'Comments out code that is not in the template: # - run: yarn build') `
        "commented-out code that isn't in the template is still reported"
    Set-File (Join-Path $good '.github/workflows/node.yaml') "name: CI`njobs:`n  lint:`n    # runs-on: ubuntu-latest`n    steps:`n      - run: yarn lint"
    Ok ((Find-Findings (Invoke-Validator $good $dtpl) 'CONFIG-DIFF' '.github/workflows/node.yaml').Count -eq 1) `
        "commenting out one of the template's lines is still reported"
    Set-File (Join-Path $dtpl '.github/workflows/node.yaml') "name: node`njobs: {}"
    Set-File (Join-Path $good '.github/workflows/node.yaml') "name: node`njobs: {}"

    Write-Host "Derived file set — a template file with no rule"
    Set-File (Join-Path $dtpl '.editorconfig') "root = true`nindent_style = tab"
    Set-File (Join-Path $good '.editorconfig') "root = true`nindent_style = space"
    $d4 = Invoke-Validator $good $dtpl
    Ok ((Find-Findings $d4 'TEMPLATE-COVERAGE' '.editorconfig').Count -eq 1) "an unrecognized template file raises TEMPLATE-COVERAGE"
    Ok ((Find-Findings $d4 'TEMPLATE-COVERAGE' '.editorconfig')[0].severity -eq 'Info') "TEMPLATE-COVERAGE is Info — a validator gap, not a maintainer defect"
    Ok ((Find-Findings $d4 'CONFIG-DIFF' '.editorconfig').Count -eq 1)       "…and it is still compared, so drift can't go silent"
    Set-File (Join-Path $good '.editorconfig') "root = true`nindent_style = tab"
    $d5 = Invoke-Validator $good $dtpl
    Ok ((Find-Findings $d5 'TEMPLATE-COVERAGE' '.editorconfig').Count -eq 1) "TEMPLATE-COVERAGE fires on the missing rule even when contents match"
    Ok ((Find-Findings $d5 'CONFIG-DIFF' '.editorconfig').Count -eq 0)       "…with no CONFIG-DIFF when the file is identical"
    Ok ($d5.counts.critical -eq 0)                                           "an Info finding does not raise the critical count"

    Write-Host "Derived file set — yarn.lock is required but never diffed"
    Set-File (Join-Path $dtpl 'yarn.lock') "# template lockfile, totally different"
    $d6 = Invoke-Validator $good $dtpl
    Ok ((Find-Findings $d6 'CONFIG-DIFF' 'yarn.lock').Count -eq 0) "yarn.lock is per-module and never diffed (the js-v1 template tracks one)"
    $nolock = Join-Path $root 'companion-module-nolock'
    Copy-Item -Recurse -Force $good $nolock
    Remove-Item -Force (Join-Path $nolock 'yarn.lock')
    $d6b = Invoke-Validator $nolock $tpl
    $lockMiss = Find-Findings $d6b 'FILE-MISSING' 'yarn.lock'
    Ok ($lockMiss.Count -eq 1)                                   "…but a module with no yarn.lock is still flagged"
    Ok ($lockMiss.Count -eq 1 -and $lockMiss[0].severity -eq 'Critical') "…as Critical, even though no template tracks it"

    # ── TS-only requirements must not leak into JS ────────────────────────────
    # This used to be a hardcoded $requiredTs list applied to every TS module. Now it falls
    # out of the template's own file list, so the JS template (which tracks no .husky/ and
    # no tsconfig) can't demand them.
    Write-Host "Derived file set — JS module vs JS template"
    $d7 = Invoke-Validator $good $tpl
    Ok ((Find-Findings $d7 'FILE-MISSING' '.husky/pre-commit').Count -eq 0) "a JS module is not asked for .husky/pre-commit"
    Ok ((Find-Findings $d7 'FILE-MISSING' 'tsconfig.json').Count -eq 0)     "a JS module is not asked for tsconfig.json"

    # ── husky: one finding per problem, not two ───────────────────────────────
    Write-Host "husky — no double report"
    $ttpl = Join-Path $root 'ts-template'
    Copy-Item -Recurse -Force $tpl $ttpl
    Set-File (Join-Path $ttpl 'tsconfig.json')       "{ `"compilerOptions`": { `"strict`": true } }"
    Set-File (Join-Path $ttpl 'tsconfig.build.json') "{ `"extends`": `"./tsconfig.json`" }"
    Set-File (Join-Path $ttpl 'eslint.config.mjs')   "export default []"
    Set-File (Join-Path $ttpl '.husky/pre-commit')   "npx lint-staged"
    $tmod = Join-Path $root 'companion-module-tsmod'
    Copy-Item -Recurse -Force $good $tmod
    Remove-Item -Recurse -Force (Join-Path $tmod 'src')
    Remove-Item -Force (Join-Path $tmod '.editorconfig') -ErrorAction SilentlyContinue
    Remove-Item -Recurse -Force (Join-Path $tmod '.github') -ErrorAction SilentlyContinue
    Set-File (Join-Path $tmod 'src/main.ts')          "// entry"
    Set-File (Join-Path $tmod 'tsconfig.json')        "{ `"compilerOptions`": { `"strict`": true } }"
    Set-File (Join-Path $tmod 'tsconfig.build.json')  "{ `"extends`": `"./tsconfig.json`" }"
    Set-File (Join-Path $tmod 'eslint.config.mjs')    "export default []"
    Set-File (Join-Path $tmod '.husky/pre-commit')    "npm test"      # differs AND drops lint-staged
    $h = Invoke-Validator $tmod $ttpl
    Ok ((Find-Findings $h 'CONFIG-DIFF' '.husky/pre-commit').Count -eq 1) "a diverging husky hook is reported as CONFIG-DIFF"
    Ok ((Find-Findings $h 'HUSKY' '.husky/pre-commit').Count -eq 0)       "…and not ALSO as HUSKY (one problem, one finding)"
    Set-File (Join-Path $tmod '.husky/pre-commit')    "npx lint-staged"
    $h2 = Invoke-Validator $tmod $ttpl
    Ok ((Find-Findings $h2 'CONFIG-DIFF' '.husky/pre-commit').Count -eq 0) "a matching husky hook is clean"
    Ok ((Find-Findings $h2 'HUSKY' $null).Count -eq 0)                     "…with no HUSKY finding either"

    # ── Runtime by API level: each level must match its own template ─────────
    # 2.0 modules are judged against the -v2.0.4 template (node22), 2.1+ against main (node26).
    # A 2.1 module must be on node26 like its template: every place still on node22 is listed in
    # one NODE-VERSION finding. node26 on a 2.0 module is a Critical MAN-RUNTIME that says why.
    $preset22 = '@companion-module/tools/tsconfig/node22/recommended-esm.json'
    $preset26 = '@companion-module/tools/tsconfig/node26/recommended.json'
    # Each template names its Node major in five places; the fixtures keep them consistent.
    $nodeSet = @{
        node22 = @{ Engines = '^22.20'; Types = '^22.19.17'; Ci = '22.x' }
        node26 = @{ Engines = '^26';    Types = '^26.6.4';   Ci = '26.x' }
    }
    function Get-NodeCiWorkflow($ci, $testCi) {
        if (-not $testCi) { $testCi = $ci }
        return "name: Node CI`non: [push]`njobs:`n  lint:`n    runs-on: ubuntu-latest`n    steps:`n      - name: Use Node.js $ci`n        uses: actions/setup-node@v6`n        with:`n          node-version: $ci`n  # test:`n  #   runs-on: ubuntu-latest`n  #   steps:`n  #     - uses: actions/setup-node@v6`n  #       with:`n  #         node-version: $testCi`n"
    }
    function Set-NodePackageFields($dir, $engines, $types) {
        $pkgText = (Get-Content -Raw (Join-Path $dir 'package.json')) -replace '"node": "\^22\.20"', "`"node`": `"$engines`""
        $pkgText = $pkgText -replace '"devDependencies": \{ ', "`"devDependencies`": { `"@types/node`": `"$types`", "
        Set-File (Join-Path $dir 'package.json') $pkgText
    }
    function New-ApiTemplate($name, $runtime, $preset) {
        $dir = Join-Path $root $name
        Copy-Item -Recurse -Force $tsTpl $dir
        Set-File (Join-Path $dir 'tsconfig.build.json') "{`n`t`"extends`": `"$preset`",`n`t`"compilerOptions`": { `"outDir`": `"./dist`" }`n}"
        Set-File (Join-Path $dir 'package.json') (Get-Content -Raw (Join-Path (New-TsModule "$name-src" '"types": ["node"]') 'package.json'))
        Set-NodePackageFields $dir $nodeSet[$runtime].Engines $nodeSet[$runtime].Types
        Set-File (Join-Path $dir '.github/workflows/node.yaml') (Get-NodeCiWorkflow $nodeSet[$runtime].Ci)
        Set-File (Join-Path $dir 'companion/manifest.json') (@'
{
  "type": "connection",
  "id": "your-module-name",
  "name": "your-module-name",
  "maintainers": [ { "name": "Your name", "email": "Your email" } ],
  "runtime": { "type": "__RT__", "api": "nodejs-ipc", "entrypoint": "../src/main.ts" },
  "keywords": []
}
'@ -replace '__RT__', $runtime)
        return $dir
    }
    $tpl20 = New-ApiTemplate 'companion-module-template-ts-api20' 'node22' $preset22
    $tpl21 = New-ApiTemplate 'companion-module-template-ts-api21' 'node26' $preset26
    function New-ApiModule($name, $baseRange, $runtime, $buildExtends, [string]$lockVersion, [string]$NodeOf = $runtime, [string]$Ci, [string]$TestCi) {
        $dir = New-TsModule $name '"types": ["node"]'
        Set-NodePackageFields $dir $nodeSet[$NodeOf].Engines $nodeSet[$NodeOf].Types
        if (-not $Ci) { $Ci = $nodeSet[$NodeOf].Ci }
        Set-File (Join-Path $dir '.github/workflows/node.yaml') (Get-NodeCiWorkflow $Ci $TestCi)
        Set-File (Join-Path $dir 'tsconfig.build.json') "{`n`t`"extends`": `"$buildExtends`",`n`t`"compilerOptions`": { `"outDir`": `"./dist`" }`n}"
        $pkgText = (Get-Content -Raw (Join-Path $dir 'package.json')) -replace '"~2\.0\.4"', "`"$baseRange`""
        Set-File (Join-Path $dir 'package.json') $pkgText
        $manText = (Get-Content -Raw (Join-Path $dir 'companion/manifest.json')) -replace '"node22"', "`"$runtime`""
        Set-File (Join-Path $dir 'companion/manifest.json') $manText
        if ($lockVersion) {
            Set-File (Join-Path $dir 'yarn.lock') "`"@companion-module/base@npm:$baseRange`":`n  version: $lockVersion`n"
        }
        return $dir
    }

    Write-Host "API 2.1 — node26 runtime + node26 tsconfig preset (matches the 2.1 template)"
    $m21 = New-ApiModule 'api21n26' '~2.1.3' 'node26' $preset26 '2.1.3'
    $r21 = Invoke-Validator $m21 $tpl21
    Ok ($r21.apiLevel -eq '2.1')                                         "reports apiLevel 2.1 (from yarn.lock)"
    Ok ($r21.baseVersion -eq '2.1.3' -and $r21.baseVersionSource -eq 'yarn.lock') "reports baseVersion + source"
    Ok ((Find-Findings $r21 'MAN-RUNTIME' $null).Count -eq 0)            "node26 on API 2.1 is not a MAN-RUNTIME"
    Ok ((Find-Findings $r21 'TSCONFIG-DIFF' 'tsconfig.build.json').Count -eq 0) "the node26 preset matches the 2.1 template"
    Ok ((Find-Findings $r21 'NODE-VERSION' $null).Count -eq 0)           "…with no NODE-VERSION"
    Ok ((Find-Findings $r21 'CONFIG-DIFF' '.github/workflows/node.yaml').Count -eq 0) "…and a matching workflow"
    Ok ($r21.counts.critical -eq 0)                                      "clean 2.1/node26 module has no criticals (got $(@($r21.findings | Where-Object severity -eq 'Critical' | ForEach-Object { $_.id }) -join ','))"

    Write-Host "API 2.1 — staying on node22: one NODE-VERSION finding lists every place"
    $m21b = New-ApiModule 'api21n22' '~2.1.3' 'node22' $preset22 '2.1.3'
    $r21b = Invoke-Validator $m21b $tpl21
    $nv = Find-Findings $r21b 'NODE-VERSION' $null
    Ok ($nv.Count -eq 1 -and $nv[0].severity -eq 'Critical')            "node22 on API 2.1 is one Critical NODE-VERSION"
    Ok ($nv.Count -eq 1 -and $nv[0].message -match "runtime\.type 'node22' -> 'node26'") "…naming the manifest runtime"
    Ok ($nv.Count -eq 1 -and $nv[0].message -match "engines\.node '\^22\.20' -> '\^26'") "…engines.node, with the template's value"
    Ok ($nv.Count -eq 1 -and $nv[0].message -match "@types/node '\^22\.19\.17' -> '\^26\.6\.4'") "…@types/node, with the template's value"
    Ok ($nv.Count -eq 1 -and $nv[0].message -match 'node26/recommended\.json')  "…the node26 tsconfig preset"
    Ok ($nv.Count -eq 1 -and $nv[0].message -match 'node\.yaml line \d+ node-version 22\.x -> 26\.x;') "…the workflow's node-version"
    Ok ($nv.Count -eq 1 -and $nv[0].message -match 'node-version 22\.x -> 26\.x \(commented out\)') "…and the commented-out test job's node-version"
    Ok ($nv.Count -eq 1 -and $nv[0].message -match "step name 'Use Node\.js 22\.x' -> 'Use Node\.js 26\.x'") "…and the workflow's 'Use Node.js' step name"
    Ok ((Find-Findings $r21b 'MAN-RUNTIME' $null).Count -eq 0)          "…and is not also a MAN-RUNTIME"
    Ok ((Find-Findings $r21b 'TSCONFIG-DIFF' 'tsconfig.build.json').Count -eq 0) "…nor a TSCONFIG-DIFF note for the preset"
    Ok ((Find-Findings $r21b 'CONFIG-DIFF' '.github/workflows/node.yaml').Count -eq 0) "…nor a CONFIG-DIFF for the workflow"

    Write-Host "API 2.1 — runtime already node26, the rest left behind"
    $m21d = New-ApiModule 'api21half' '~2.1.3' 'node26' $preset26 '2.1.3' -NodeOf 'node22'
    $r21d = Invoke-Validator $m21d $tpl21
    $nvd = Find-Findings $r21d 'NODE-VERSION' $null
    Ok ($nvd.Count -eq 1 -and $nvd[0].severity -eq 'High')              "a node26 runtime with node22 elsewhere is a High NODE-VERSION"
    Ok ($nvd.Count -eq 1 -and $nvd[0].message -notmatch 'runtime\.type') "…that does not list the (correct) runtime"
    Ok ($nvd.Count -eq 1 -and $nvd[0].message -match '@types/node' -and $nvd[0].message -match 'engines\.node' -and $nvd[0].message -match 'node\.yaml') "…but lists engines, @types/node and the workflow"

    Write-Host "API 2.1 — only the commented-out test job is behind"
    $m21f = New-ApiModule 'api21ci' '~2.1.3' 'node26' $preset26 '2.1.3' -TestCi '22.x'
    $r21f = Invoke-Validator $m21f $tpl21
    $nvf = Find-Findings $r21f 'NODE-VERSION' $null
    Ok ($nvf.Count -eq 1 -and $nvf[0].severity -eq 'High' -and $nvf[0].message -match '\(commented out\)') "a stale commented-out node-version is still listed (High)"
    Ok ((Find-Findings $r21f 'CONFIG-DIFF' '.github/workflows/node.yaml').Count -eq 0) "…and is not also a CONFIG-DIFF"

    Write-Host "API 2.0 — node26 is a version mismatch"
    $m20 = New-ApiModule 'api20n26' '~2.0.4' 'node26' $preset26 '2.0.4'
    $r20 = Invoke-Validator $m20 $tpl20
    $rt = Find-Findings $r20 'MAN-RUNTIME' 'companion/manifest.json'
    Ok ($rt.Count -eq 1 -and $rt[0].severity -eq 'Critical')            "node26 on API 2.0 is a Critical MAN-RUNTIME"
    Ok ($rt.Count -eq 1 -and $rt[0].message -match '>= 2\.1')            "…whose message says node26 needs base >= 2.1"
    Ok ((Find-Findings $r20 'TSCONFIG-DIFF' 'tsconfig.build.json').Count -eq 1) "node26 preset on API 2.0 is a TSCONFIG-DIFF note (MAN-RUNTIME carries the block)"
    Ok ((Find-Findings $r20 'NODE-VERSION' $null).Count -eq 0)           "…and no NODE-VERSION (the base is too old, not the Node version)"

    Write-Host "API 2.0 — node22 matches the 2.0 template"
    $m20b = New-ApiModule 'api20n22' '~2.0.4' 'node22' $preset22 '2.0.4'
    $r20b = Invoke-Validator $m20b $tpl20
    Ok ((Find-Findings $r20b 'MAN-RUNTIME' $null).Count -eq 0)           "node22 on API 2.0 is fine"
    Ok ((Find-Findings $r20b 'TSCONFIG-DIFF' 'tsconfig.build.json').Count -eq 0) "…with no tsconfig note"
    Ok ((Find-Findings $r20b 'NODE-VERSION' $null).Count -eq 0)          "…and no NODE-VERSION"

    Write-Host "API 2.1 — another tsconfig change"
    $m21c = New-ApiModule 'api21mix' '~2.1.3' 'node26' $preset26 '2.1.3'
    Set-File (Join-Path $m21c 'tsconfig.build.json') "{`n`t`"extends`": `"$preset26`",`n`t`"compilerOptions`": { `"outDir`": `"./build`" }`n}"
    $r21c = Invoke-Validator $m21c $tpl21
    Ok ((Find-Findings $r21c 'TSCONFIG-DIFF' 'tsconfig.build.json').Count -eq 1) "any other tsconfig difference is a TSCONFIG-DIFF note"

    Write-Host "API 2.1 — an unknown runtime is still flagged"
    $m21e = New-ApiModule 'api21n18' '~2.1.3' 'node18' $preset26 '2.1.3'
    $r21e = Invoke-Validator $m21e $tpl21
    $rt18 = Find-Findings $r21e 'NODE-VERSION' 'companion/manifest.json'
    Ok ($rt18.Count -eq 1 -and $rt18[0].message -match "'node18' -> 'node26'") "node18 on API 2.1 names the required runtime"

    # ── API 1.x on Node 26: allowed from @companion-module/base 1.15.0 ─────────
    # The v1 templates stay on node22. A 1.15+ module may run on node26 instead, held to Node 26 in
    # every place with the main template's values; an older base on node26 is a Critical MAN-RUNTIME.
    $tplV1 = New-ApiTemplate 'companion-module-template-ts-x1-v1' 'node22' $preset22
    Copy-Item -Recurse -Force $tpl21 (Join-Path $root 'companion-module-template-ts-x1')   # the main sibling, on node26

    Write-Host "API 1.x — base 1.15 on node26 everywhere"
    $m1a = New-ApiModule 'api1n26' '~1.15.0' 'node26' $preset26 '1.15.0'
    $r1a = Invoke-Validator $m1a $tplV1
    Ok ((Find-Findings $r1a 'MAN-RUNTIME' $null).Count -eq 0)             "node26 on base 1.15 is not a MAN-RUNTIME"
    Ok ((Find-Findings $r1a 'NODE-VERSION' $null).Count -eq 0)            "…and no NODE-VERSION"
    Ok ((Find-Findings $r1a 'TSCONFIG-DIFF' 'tsconfig.build.json').Count -eq 0) "…and the node26 preset is no tsconfig note"
    Ok ((Find-Findings $r1a 'CONFIG-DIFF' '.github/workflows/node.yaml').Count -eq 0) "…and node-version 26.x in the workflow is no CONFIG-DIFF"

    Write-Host "API 1.x — base 1.15 on node22 matches the v1 template"
    $m1b = New-ApiModule 'api1n22' '~1.15.0' 'node22' $preset22 '1.15.0'
    $r1b = Invoke-Validator $m1b $tplV1
    Ok ((Find-Findings $r1b 'MAN-RUNTIME' $null).Count -eq 0 -and (Find-Findings $r1b 'NODE-VERSION' $null).Count -eq 0) "node22 on base 1.15 is fine too"

    Write-Host "API 1.x — base 1.15 on node26, the rest still on Node 22 and old tools"
    $m1c = New-ApiModule 'api1half' '~1.15.0' 'node26' $preset26 '1.15.0' -NodeOf 'node22'
    Set-File (Join-Path $m1c 'package.json') ((Get-Content -Raw (Join-Path $m1c 'package.json')) -replace '"\^3\.0\.1"', '"^2.6.1"')
    $r1c = Invoke-Validator $m1c $tplV1
    $nv1 = Find-Findings $r1c 'NODE-VERSION' $null
    Ok ($nv1.Count -eq 1 -and $nv1[0].severity -eq 'High')               "one High NODE-VERSION"
    Ok ($nv1.Count -eq 1 -and $nv1[0].message -match "engines\.node '\^22\.20' -> '\^26'") "…asking for the node26 engines, not the v1 template's"
    Ok ($nv1.Count -eq 1 -and $nv1[0].message -match "@types/node '\^22\.19\.17' -> '\^26\.6\.4'") "…and the main template's @types/node"
    Ok ($nv1.Count -eq 1 -and $nv1[0].message -match 'node-version 22\.x -> 26\.x')  "…and the workflow's Node 26"
    Ok ($nv1.Count -eq 1 -and $nv1[0].message -match "@companion-module/tools '\^2\.6\.1' -> '\^2\.9\.1'") "…and tools 2.9 or later"
    Ok ($nv1.Count -eq 1 -and $nv1[0].message -match 'base 1\.15\.0')    "…saying why Node 26 is allowed"
    Ok ((Find-Findings $r1c 'MAN-RUNTIME' $null).Count -eq 0)             "…and no MAN-RUNTIME"

    Write-Host "API 1.x — node26 on base 1.14 is too early"
    $m1d = New-ApiModule 'api1old' '~1.14.1' 'node26' $preset26 '1.14.1'
    $r1d = Invoke-Validator $m1d $tplV1
    $rt1 = Find-Findings $r1d 'MAN-RUNTIME' 'companion/manifest.json'
    Ok ($rt1.Count -eq 1 -and $rt1[0].severity -eq 'Critical')            "node26 on base 1.14 is a Critical MAN-RUNTIME"
    Ok ($rt1.Count -eq 1 -and $rt1[0].message -match '>= 1\.15\.0')      "…whose message says node26 needs base >= 1.15.0"

    # ── Template selection by API level (auto-detected, no -TemplateDir) ─────
    # base 1.x → "-v1", 2.0 → pinned "-v2.0.4", 2.1+ → main. A missing pinned folder must be
    # an error, never a silent fallback to main (wrong template = false findings).
    Write-Host "template selection by API level"
    $selRoot = Join-Path $root 'templates-select'
    New-Item -ItemType Directory -Path $selRoot -Force | Out-Null
    Copy-Item -Recurse -Force $tpl21 (Join-Path $selRoot 'companion-module-template-ts')
    Copy-Item -Recurse -Force $tpl20 (Join-Path $selRoot 'companion-module-template-ts-v2.0.4')
    $prevTplDir = $env:COMPANION_TEMPLATES_DIR
    try {
        $env:COMPANION_TEMPLATES_DIR = $selRoot
        function Invoke-AutoTemplate($ModuleDir) {
            $out = & pwsh -NoProfile -File $validator -ModuleDir $ModuleDir -SkipTemplateFreshness -Json 2>&1
            $code = $LASTEXITCODE
            $text = ($out | Out-String)
            $json = $null
            if ($code -ne 2) { try { $json = ($out | Where-Object { $_ -is [string] } | Out-String) | ConvertFrom-Json } catch { } }
            return [pscustomobject]@{ Code = $code; Json = $json; Text = $text }
        }
        $m20s = New-ApiModule 'sel20' '~2.0.4' 'node22' $preset22 '2.0.4'
        $s20 = Invoke-AutoTemplate $m20s
        Ok ($s20.Json -and $s20.Json.templateRevision.leaf -eq 'companion-module-template-ts-v2.0.4') "an API 2.0 module is judged against the pinned -v2.0.4 template"

        $m21s = New-ApiModule 'sel21' '~2.1.3' 'node26' $preset26 '2.1.3'
        $s21 = Invoke-AutoTemplate $m21s
        Ok ($s21.Json -and $s21.Json.templateRevision.leaf -eq 'companion-module-template-ts') "an API 2.1 module is judged against main"

        Remove-Item -Recurse -Force (Join-Path $selRoot 'companion-module-template-ts-v2.0.4')
        $sMissing = Invoke-AutoTemplate $m20s
        Ok ($sMissing.Code -eq 2 -and $sMissing.Text -match 'companion-module-template-ts-v2\.0\.4') "a missing -v2.0.4 folder is an error naming it (no fallback to main)"
    } finally {
        $env:COMPANION_TEMPLATES_DIR = $prevTplDir
    }
}
finally {
    $env:COMPANION_TEMPLATE_FRESHNESS_TTL = $script:prevTtl
    if (Test-Path $root) { Remove-Item -Recurse -Force $root }
}

Write-Host ""
Write-Host "$($script:pass) passed, $($script:fail) failed" -ForegroundColor ($(if ($script:fail) { 'Red' } else { 'Green' }))
if ($script:fail) { exit 1 }
