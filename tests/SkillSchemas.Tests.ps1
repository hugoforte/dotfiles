# Pester 5 suite for the JSON Schemas beside the skills (ai/skills/*/*.schema.json), which a parent
# thread passes as outputSchema when it waits on a child's result. Each must be JSON, and every key an
# object schema requires must be one of its properties, or no result could ever satisfy it.

BeforeDiscovery {
    $RepoRoot = Split-Path -Parent $PSScriptRoot
    $schemas = @(Get-ChildItem -Path (Join-Path $RepoRoot 'ai/skills') -Filter '*.schema.json' -Recurse -File |
            ForEach-Object { @{ Name = "$($_.Directory.Name)/$($_.Name)"; Path = $_.FullName } })
}

BeforeAll {
    # The required keys, at every depth, that the object schema holding them does not define.
    function Get-UndefinedRequired($Node, [string]$At = '$') {
        if ($Node -is [Array]) {
            for ($i = 0; $i -lt $Node.Count; $i++) { Get-UndefinedRequired $Node[$i] "$At[$i]" }
            return
        }
        if ($Node -isnot [pscustomobject]) { return }
        $required = $Node.PSObject.Properties['required']
        if ($required) {
            $defined = if ($Node.properties) { @($Node.properties.PSObject.Properties.Name) } else { @() }
            foreach ($key in $required.Value) { if ($defined -notcontains $key) { "$At requires $key" } }
        }
        foreach ($property in $Node.PSObject.Properties) { Get-UndefinedRequired $property.Value "$At.$($property.Name)" }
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
}
