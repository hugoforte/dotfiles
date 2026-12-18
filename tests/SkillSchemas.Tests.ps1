# Pester 5 suite for the JSON Schemas beside the skills (ai/skills/*/*.schema.json), which a parent
# thread passes as outputSchema when it waits on a child's result. Each must parse, and every key an
# object schema requires must be one of its own properties: one that is not is a typo, and under
# additionalProperties false no result could ever satisfy it.

BeforeDiscovery {
    $RepoRoot = Split-Path -Parent $PSScriptRoot
    $schemas = @(Get-ChildItem -Path (Join-Path $RepoRoot 'ai/skills') -Filter '*.schema.json' -Recurse -File |
            ForEach-Object { @{ Name = "$($_.Directory.Name)/$($_.Name)"; Path = $_.FullName } })
}

BeforeAll {
    # The required keys, at every depth, that the object schema holding them does not define. It walks
    # only the keywords whose values are schemas, so a property that is itself named "required" is data.
    function Get-UndefinedRequired($Node, [string]$At = '$') {
        if ($Node -isnot [pscustomobject]) { return }
        $required = $Node.PSObject.Properties['required']
        if ($required -and $required.Value -is [Array]) {
            $defined = if ($Node.properties) { @($Node.properties.PSObject.Properties.Name) } else { @() }
            foreach ($key in $required.Value) { if ($defined -cnotcontains $key) { "$At requires $key" } }
        }
        foreach ($map in 'properties', '$defs', 'definitions') {
            $children = $Node.PSObject.Properties[$map]
            if ($children -and $children.Value -is [pscustomobject]) {
                foreach ($child in $children.Value.PSObject.Properties) { Get-UndefinedRequired $child.Value "$At.$map.$($child.Name)" }
            }
        }
        foreach ($keyword in 'items', 'additionalProperties', 'not', 'if', 'then', 'else') {
            $child = $Node.PSObject.Properties[$keyword]
            if ($child) { Get-UndefinedRequired $child.Value "$At.$keyword" }
        }
        foreach ($list in 'allOf', 'anyOf', 'oneOf') {
            $children = $Node.PSObject.Properties[$list]
            if ($children) { $i = 0; foreach ($child in @($children.Value)) { Get-UndefinedRequired $child "$At.$list[$i]"; $i++ } }
        }
    }
}

Describe 'skill output schemas' {
    It 'finds at least one schema' -ForEach @(@{ Count = $schemas.Count }) {
        $Count | Should -BeGreaterThan 0
    }

    It '<Name> is a JSON object schema whose required keys are all defined' -ForEach $schemas {
        $schema = Get-Content -Raw -LiteralPath $Path | ConvertFrom-Json
        $schema.type | Should -Be 'object'
        @(Get-UndefinedRequired $schema) | Should -BeNullOrEmpty
    }

    Context 'the adversarial review result' {
        # Fixes that fail twice stay local (hf-adversarial-review, Step 4), so a check result
        # names the commit it ran on, which is the PR's head only when the fixes were pushed.
        It 'names the commit each PR''s checks ran on' {
            $RepoRoot = Split-Path -Parent $PSScriptRoot
            $schema = Get-Content -Raw -LiteralPath (Join-Path $RepoRoot 'ai/skills/hf-adversarial-review/review-result.schema.json') | ConvertFrom-Json
            $checks = $schema.properties.prs.items.properties.checks
            $checks.type | Should -Be 'object'
            @($checks.required) | Should -Be @('status', 'scope', 'sha')
            @($checks.properties.status.enum) | Should -Be @('green', 'red', 'not run')
            $checks.properties.sha.pattern | Should -Be '^[0-9a-f]{40}$'
        }

        # Step 3 runs the checks before Step 4 commits, so failing fixes may never be committed:
        # the scope says whether sha is the pushed head, an unpushed commit, or the commit under
        # uncommitted changes.
        It 'says what the checked commit is: <Scope>' -ForEach @(
            @{ Scope = 'pushed' }, @{ Scope = 'local-commit' }, @{ Scope = 'worktree' }
        ) {
            $RepoRoot = Split-Path -Parent $PSScriptRoot
            $schema = Get-Content -Raw -LiteralPath (Join-Path $RepoRoot 'ai/skills/hf-adversarial-review/review-result.schema.json') | ConvertFrom-Json
            $scopeSchema = $schema.properties.prs.items.properties.checks.properties.scope
            @($scopeSchema.enum) | Should -Be @('pushed', 'local-commit', 'worktree')
            $scopeSchema.description | Should -Match ([regex]::Escape("${Scope}:"))
        }

        It 'and the skill''s Step 4 names each scope' {
            $RepoRoot = Split-Path -Parent $PSScriptRoot
            $skill = Get-Content -Raw -LiteralPath (Join-Path $RepoRoot 'ai/skills/hf-adversarial-review/SKILL.md')
            foreach ($scope in 'pushed', 'local-commit', 'worktree') { $skill | Should -Match ([regex]::Escape("``$scope``")) }
        }
    }

    Context 'the check itself' {
        It 'reports a required key that is undefined: <Name>' -ForEach @(
            @{ Name = 'at the top'; Json = '{"type":"object","required":["a"],"properties":{"b":{}}}'; Says = '$ requires a' }
            @{ Name = 'under items'; Json = '{"type":"object","properties":{"x":{"type":"array","items":{"type":"object","required":["a"],"properties":{}}}}}'; Says = '$.properties.x.items requires a' }
            @{ Name = 'by case'; Json = '{"type":"object","required":["A"],"properties":{"a":{}}}'; Says = '$ requires A' }
            @{ Name = 'in a $defs schema'; Json = '{"type":"object","$defs":{"d":{"type":"object","required":["a"]}}}'; Says = '$.$defs.d requires a' }
        ) {
            @(Get-UndefinedRequired ($Json | ConvertFrom-Json)) | Should -Be @($Says)
        }

        It 'leaves a property named required alone, and passes a schema whose keys are all defined' {
            $json = '{"type":"object","required":["required"],"properties":{"required":{"type":"boolean"}}}'
            @(Get-UndefinedRequired ($json | ConvertFrom-Json)) | Should -BeNullOrEmpty
        }
    }
}
