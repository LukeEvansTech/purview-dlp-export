BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..' 'src' 'PurviewDlpExport.psd1') -Force
    Import-Module (Join-Path $PSScriptRoot '..' 'src' 'PurviewDlpRender.psm1') -Force

    $raw  = Get-Content (Join-Path $PSScriptRoot 'fixtures' 'raw-purview-sample.json') -Raw | ConvertFrom-Json
    $norm = ConvertTo-NormalisedBaseline -Inventory $raw
    $script:view = ConvertTo-DlpView -Normalised $norm.Normalised
}

Describe 'ConvertTo-DlpView shape' {
    It 'returns the three policies' {
        $script:view.Policies.Count | Should -Be 3
    }
    It 'orders policies by priority then name' {
        $script:view.Policies[0].Name | Should -Be 'Block Credential Leakage'   # priority 0
        $script:view.Policies[2].Name | Should -Be 'Legacy Keyword Blocks'      # priority 2
    }
}

Describe 'policy-level interpretation' {
    BeforeAll { $script:p = $script:view.Policies | Where-Object Name -eq 'Block Credential Leakage' }

    It 'maps workload tokens to friendly names' {
        $script:p.Workloads | Should -Be 'Exchange, SharePoint, OneDrive'
    }
    It 'maps Enable mode to Enforce' {
        $script:p.Mode | Should -Be 'Enforce'
    }
    It 'orders child rules by priority' {
        $script:p.Rules[0].Name | Should -Be 'Block AWS Access Keys'            # priority 0
        $script:p.Rules[-1].Name | Should -Be 'Block UK PII (Advanced Rule)'    # priority 5
    }
}

Describe 'rule condition interpretation' {
    It 'renders advanced-rule confidence and instance counts' {
        $r = ($script:view.Policies | Where-Object Name -eq 'Block Credential Leakage').Rules |
            Where-Object Name -eq 'Block UK PII (Advanced Rule)'
        $r.DetectionSummary | Should -Be "U.K. Driver's License Number, Credit Card Number"
        ($r.Conditions -join "`n") | Should -Match "U.K. Driver's License Number.*medium confidence.*10\+"
        ($r.Conditions -join "`n") | Should -Match "Credit Card Number.*high confidence.*1\+"
    }
    It 'renders orphan SIT references visibly' {
        $r = ($script:view.Policies | Where-Object Name -eq 'Block Credential Leakage').Rules |
            Where-Object Name -eq 'Block Orphan SIT Reference'
        ($r.Conditions -join "`n") | Should -Match 'orphan id=sit-deleted-orphan-99999'
    }
    It 'renders keyword and file-extension conditions' {
        $r = ($script:view.Policies | Where-Object Name -eq 'Legacy Keyword Blocks').Rules |
            Where-Object Name -eq 'Block Credit Card Number Phrases'
        ($r.Conditions -join "`n") | Should -Match 'card number, credit card, cvv'
        ($r.Conditions -join "`n") | Should -Match 'pan, card-number'
    }
    It 'renders label conditions and exceptions' {
        $r = ($script:view.Policies | Where-Object Name -eq 'Sensitivity Label Enforcement').Rules |
            Where-Object Name -eq 'Block Highly Confidential External'
        ($r.Conditions -join "`n") | Should -Match 'Highly Confidential'
        ($r.Exceptions -join "`n") | Should -Match 'example\.com'
    }
}

Describe 'rule action and status interpretation' {
    It 'renders block + notify actions' {
        $r = ($script:view.Policies | Where-Object Name -eq 'Block Credential Leakage').Rules |
            Where-Object Name -eq 'Block AWS Access Keys'
        ($r.Actions -join "`n") | Should -Match 'block'
        ($r.Actions -join "`n") | Should -Match 'LastModifier, Owner'
    }
    It 'marks a disabled rule as not enabled' {
        $r = ($script:view.Policies | Where-Object Name -eq 'Legacy Keyword Blocks').Rules |
            Where-Object Name -eq 'Block Credit Card Number Phrases'
        $r.Enabled | Should -BeFalse
    }
}

Describe 'regression: de-greedy DetectionSummary regex' {
    It 'preserves acronym parens in SIT names (e.g. SSN)' {
        # Realistic normalised shape: the normaliser backfills an inline, resolved
        # ContentContainsSensitiveInformation (the source of names) and preserves the raw
        # AdvancedRule (the source of confidence/instance-count, looked up by id). The detector
        # name "U.S. Social Security Number (SSN)" must appear verbatim in DetectionSummary
        # (acronym preserved), while the appended "(high confidence, 1+ instances)" detail must
        # appear only in the full Conditions line, never folded into the summary.
        $advancedRule = @{
            Condition = @{
                SubConditions = @(
                    @{
                        ConditionName = 'ContentContainsSensitiveInformation'
                        Value         = @(
                            @{
                                id              = 'sit-ssn'
                                name            = 'U.S. Social Security Number (SSN)'
                                confidencelevel = 'High'
                                mincount        = '1'
                                maxcount        = '-1'
                            }
                        )
                    }
                )
            }
        } | ConvertTo-Json -Depth 10

        $normInput = [PSCustomObject]@{
            Policies = @(
                [PSCustomObject]@{
                    Name     = 'Test Policy'
                    Mode     = 'Enable'
                    Enabled  = $true
                    Priority = 0
                    Workload = 'Exchange'
                }
            )
            Rules = @(
                [PSCustomObject]@{
                    Name             = 'Test Rule'
                    ParentPolicyName = 'Test Policy'
                    Mode             = 'Enable'
                    Priority         = 0
                    AdvancedRule     = $advancedRule
                    ContentContainsSensitiveInformation = @(
                        [PSCustomObject]@{ Name = 'U.S. Social Security Number (SSN)'; id = 'sit-ssn' }
                    )
                }
            )
            ReferencedSits   = @()
            ReferencedLabels = @()
        }

        $v = ConvertTo-DlpView -Normalised $normInput
        $rule = $v.Policies[0].Rules[0]
        # Acronym preserved, confidence detail NOT folded into the summary:
        $rule.DetectionSummary | Should -Be 'U.S. Social Security Number (SSN)'
        # Confidence/count enriched by id and shown in the full condition line:
        ($rule.Conditions -join "`n") | Should -Match 'U\.S\. Social Security Number \(SSN\) \(high confidence, 1\+ instances\)'
    }
}

Describe 'regression: non-advanced SIT acronym preserved in DetectionSummary' {
    It 'preserves acronym parens in non-advanced SIT name with no confidence/count suffix' {
        # A non-advanced rule (no AdvancedRule) whose SIT name contains parens "(SSN)".
        # With no detail suffix appended, the old regex would incorrectly strip the acronym.
        # The new structured approach derives DetectionSummary directly from the Name field.
        $normInput = [PSCustomObject]@{
            Policies = @(
                [PSCustomObject]@{
                    Name     = 'Test Policy'
                    Mode     = 'Enable'
                    Enabled  = $true
                    Priority = 0
                    Workload = 'Exchange'
                }
            )
            Rules = @(
                [PSCustomObject]@{
                    Name                                = 'Test Rule'
                    ParentPolicyName                    = 'Test Policy'
                    Mode                                = 'Enable'
                    Priority                            = 0
                    ContentContainsSensitiveInformation = @(
                        [PSCustomObject]@{ name = 'U.S. Social Security Number (SSN)'; id = 'sit-ssn' }
                    )
                }
            )
            ReferencedSits   = @()
            ReferencedLabels = @()
        }

        $v = ConvertTo-DlpView -Normalised $normInput
        $rule = $v.Policies[0].Rules[0]
        $rule.DetectionSummary | Should -Be 'U.S. Social Security Number (SSN)'
    }
}

Describe 'regression: missing optional fields do not throw' {
    It 'handles policy and rule with no Enabled/Workload/Priority/Mode without throwing' {
        # A policy with only Name and a rule with only Name + ParentPolicyName.
        # All optional fields (Enabled, Workload, Priority, Mode) are absent.
        $normInput = [PSCustomObject]@{
            Policies = @(
                [PSCustomObject]@{
                    Name = 'Bare Policy'
                }
            )
            Rules = @(
                [PSCustomObject]@{
                    Name             = 'Bare Rule'
                    ParentPolicyName = 'Bare Policy'
                }
            )
            ReferencedSits   = @()
            ReferencedLabels = @()
        }

        { ConvertTo-DlpView -Normalised $normInput } | Should -Not -Throw

        $v    = ConvertTo-DlpView -Normalised $normInput
        $pol  = $v.Policies[0]
        $rule = $pol.Rules[0]

        # Absent Mode on policy -> '(unknown)'; absent Workload -> '(none)'
        $pol.Mode     | Should -Be '(unknown)'
        $pol.Workloads | Should -Be '(none)'

        # Absent Mode on rule -> '(unknown)'
        $rule.Mode | Should -Be '(unknown)'
    }
}

Describe 'regression: advanced-rule nested Groups (label) shape does not crash' {
    # Mirrors the real Purview shape (codelooks "Highly Confidential" rule): a sensitivity-label
    # condition is stored in AdvancedRule as a nested { Operator, Groups:[{ Labels:[{Name,Id,Type}] }] }
    # item with NO top-level 'name'. The old Get-RuleDetector iterated these items and accessed
    # $item.name, throwing under StrictMode. Names/kinds must instead come from the normaliser's
    # resolved HasSensitiveInformation.
    BeforeAll {
        $advJson = '{"Version":"1.0","Condition":{"Operator":"And","SubConditions":[{"ConditionName":"ContentContainsSensitiveInformation","Value":[{"Operator":"And","Groups":[{"Name":"Default","Operator":"Or","Labels":[{"Name":"11111111-1111-1111-1111-111111111111","Id":"11111111-1111-1111-1111-111111111111","Type":"Sensitivity"}]}]}]}]}}'
        $rule = [PSCustomObject]@{
            Name             = 'Label Rule'
            ParentPolicyName = 'P'
            Mode             = 'Enable'
            Priority         = 0
            Disabled         = $false
            AdvancedRule     = $advJson
            HasSensitiveInformation = @([PSCustomObject]@{ Name = 'Highly Confidential'; id = '11111111-1111-1111-1111-111111111111'; type = 'label'; Orphan = $false })
            BlockAccess      = $true
        }
        $policy = [PSCustomObject]@{ Name = 'P'; Mode = 'Enable'; Enabled = $true; Priority = 0; Workload = 'Exchange' }
        $script:normInput = [PSCustomObject]@{ Policies = @($policy); Rules = @($rule); ReferencedSits = @(); ReferencedLabels = @() }
    }

    It 'does not throw on the nested Groups shape' {
        { ConvertTo-DlpView -Normalised $script:normInput } | Should -Not -Throw
    }

    It 'renders the resolved label name from HasSensitiveInformation' {
        $view = ConvertTo-DlpView -Normalised $script:normInput
        $r = $view.Policies[0].Rules[0]
        ($r.Conditions -join "`n") | Should -Match 'Label: Highly Confidential'
        $r.DetectionSummary | Should -Be 'Highly Confidential'
    }
}

Describe 'regression: SubCondition without ConditionName does not crash' {
    # Real tenants emit nested grouping nodes ({"Operator":"And","SubConditions":[...]}) inside
    # Condition.SubConditions alongside leaf conditions. These have no ConditionName property.
    # Get-RuleDetectorDetail accessed $sub.ConditionName directly, which throws under
    # Set-StrictMode -Version Latest on PS 5.1.
    BeforeAll {
        $advJson = '{"Condition":{"Operator":"And","SubConditions":[' +
            '{"Operator":"Or","SubConditions":[{"ConditionName":"ContentContainsSensitiveInformation","Value":[{"id":"sit-1"}]}]},' +
            '{"ConditionName":"ContentIsShared","Value":"InOrganization"}' +
            ']}}'
        $rule = [PSCustomObject]@{
            Name             = 'Nested Group Rule'
            ParentPolicyName = 'P'
            Mode             = 'Enable'
            Priority         = 0
            Disabled         = $false
            AdvancedRule     = $advJson
        }
        $policy = [PSCustomObject]@{ Name = 'P'; Mode = 'Enable'; Enabled = $true; Priority = 0; Workload = 'Exchange' }
        $script:nestedNorm = [PSCustomObject]@{ Policies = @($policy); Rules = @($rule); ReferencedSits = @(); ReferencedLabels = @() }
    }

    It 'does not throw when a SubCondition has no ConditionName property' {
        { ConvertTo-DlpView -Normalised $script:nestedNorm } | Should -Not -Throw
    }
}

Describe 'nested condition groups reach every rendered output' {
    BeforeAll {
        function ConvertTo-LeafJson {
            param([string] $Id, [string] $Level, [string] $Min)
            '{"ConditionName":"ContentContainsSensitiveInformation","Value":[{"id":"' + $Id +
            '","name":"raw","confidencelevel":"' + $Level + '","mincount":"' + $Min + '","maxcount":"-1"}]}'
        }
        function ConvertTo-GroupJson {
            param([string] $Operator, [string[]] $Children)
            '{"Operator":"' + $Operator + '","SubConditions":[' + ($Children -join ',') + ']}'
        }
        function Get-RenderedRule {
            # Runs one made-up AdvancedRule condition through the whole pipeline.
            param([string] $Condition)
            $inv = [PSCustomObject]@{
                Policies         = @([PSCustomObject]@{ Name = 'P'; Mode = 'Enable'; Enabled = $true; Priority = 0; Workload = 'Exchange' })
                Rules            = @([PSCustomObject]@{ Name = 'R'; ParentPolicyName = 'P'; Mode = 'Enable'; Priority = 0
                        AdvancedRule = '{"Version":"1.0","Condition":' + $Condition + '}' })
                ReferencedSits   = @([PSCustomObject]@{ Id = 'sit-a'; Name = 'SIT A' }, [PSCustomObject]@{ Id = 'sit-b'; Name = 'SIT B' })
                ReferencedLabels = @([PSCustomObject]@{ Id = '11111111-1111-1111-1111-111111111111'; Name = 'Secret' })
            }
            $norm = (ConvertTo-NormalisedBaseline -Inventory $inv).Normalised
            $view = ConvertTo-DlpView -Normalised $norm
            $common = @{ View = $view; OutDir = $TestDrive; Tenant = 't'; DateStamp = '20260101' }
            [PSCustomObject]@{
                Refs       = @($norm.Rules[0].ContentContainsSensitiveInformation)
                Summary    = $view.Policies[0].Rules[0].DetectionSummary
                Conditions = @($view.Policies[0].Rules[0].Conditions)
                Overview   = Get-Content (Export-DlpOverviewMarkdown @common).OverviewPath -Raw
                Detail     = Get-Content (Export-DlpDetailMarkdown @common).DetailPath -Raw
                Csv        = Import-Csv (Export-DlpMatrixCsv @common).MatrixPath
            }
        }
    }

    It 'shows a detector nested <Name>' -TestCases @(
        @{ Name = 'one level'; Depth = 1 }
        @{ Name = 'two levels'; Depth = 2 }
    ) {
        $condition = ConvertTo-LeafJson 'sit-a' 'High' '5'
        foreach ($i in 0..$Depth) { $condition = ConvertTo-GroupJson 'And' $condition }
        $r = Get-RenderedRule $condition
        $line = 'SIT: SIT A (high confidence, 5+ instances)'
        $r.Summary | Should -Be 'SIT A'
        $r.Conditions | Should -Be $line
        $r.Overview | Should -Match '\| SIT A \|'
        $r.Detail | Should -Match '- Detects: SIT A'
        $r.Detail | Should -Match ([regex]::Escape("  - $line"))
        $r.Csv.Detects | Should -Be 'SIT A'
        $r.Csv.Conditions | Should -Be $line
    }

    It 'marks detectors in a NOT group and keeps thresholds per occurrence' {
        # (A high 5+ OR B) AND NOT (label AND (A low 1+)) AND NOT NOT B
        $label = '{"ConditionName":"ContentContainsSensitiveInformation","Value":[{"Groups":[{"Operator":"Or","Labels":[{"name":"{11111111-1111-1111-1111-111111111111}","type":"Sensitivity"},{"name":"Public","type":"Sensitivity"}]}]}]}'
        $r = Get-RenderedRule (ConvertTo-GroupJson 'And' @(
                (ConvertTo-GroupJson 'Or' @((ConvertTo-LeafJson 'sit-a' 'High' '5'), (ConvertTo-LeafJson 'sit-b' 'Medium' '2')))
                (ConvertTo-GroupJson 'NOT' (ConvertTo-GroupJson 'And' @($label, (ConvertTo-LeafJson 'sit-a' 'Low' '1'))))
                (ConvertTo-GroupJson 'Not' (ConvertTo-GroupJson 'Not' (ConvertTo-LeafJson 'sit-b' 'High' '9')))
            ))
        $lines = @(
            'SIT: SIT A (high confidence, 5+ instances)'
            'SIT: SIT B (medium confidence, 2+ instances)'
            'SIT: NOT SIT A (low confidence, 1+ instances)'
            'SIT: SIT B (high confidence, 9+ instances)'
            'Label: NOT Secret'
            'Label: NOT Public'
        )
        $summary = 'SIT A, SIT B, NOT SIT A, NOT Secret, NOT Public'
        $r.Conditions | Should -Be $lines
        $r.Overview | Should -Match ([regex]::Escape("| $summary |"))
        $r.Detail | Should -Match ([regex]::Escape("- Detects: $summary"))
        foreach ($line in $lines) { $r.Detail | Should -Match ([regex]::Escape("  - $line")) }
        $r.Csv.Detects | Should -Be $summary
        $r.Csv.Conditions | Should -Be ($lines -join '; ')
        $r.Refs[2].Negated | Should -BeTrue
        $r.Refs[0].PSObject.Properties.Name | Should -Not -Contain 'Negated'
    }

    It 'skips empty objects and pairs thresholds correctly around an empty Groups array' {
        $empty = '{"ConditionName":"ContentContainsSensitiveInformation","Value":[{"id":"sit-a","mincount":"3","Groups":[]},{"Groups":[{},{"Sensitivetypes":[{}]}]},{}]}'
        $r = Get-RenderedRule (ConvertTo-GroupJson 'And' @(
                '{}', $empty, (ConvertTo-LeafJson 'sit-a' 'High' '5'), (ConvertTo-GroupJson 'Not' (ConvertTo-LeafJson 'sit-a' 'Low' '1'))
            ))
        $r.Conditions | Should -Be @(
            'SIT: SIT A (high confidence, 5+ instances)'
            'SIT: NOT SIT A (low confidence, 1+ instances)'
        )
    }

    It 'keeps a trainable classifier that has a name but no Id' {
        # The shape Get-DlpComplianceRule returns for classifiers.
        $leaf = '{"ConditionName":"ContentContainsSensitiveInformation","Value":[{"Groups":[{"Sensitivetypes":[' +
            '{"Name":"Healthcare","Classifiertype":"MLModel","confidencelevel":"High"},{"Id":"sit-a","Name":"raw"}],"Labels":[{"Name":"Healthcare","Type":"Sensitivity"}]}]}]}'
        $r = Get-RenderedRule (ConvertTo-GroupJson 'And' (ConvertTo-GroupJson 'Not' $leaf))
        $r.Conditions | Should -Be @('SIT: NOT Healthcare (high confidence)', 'SIT: NOT SIT A', 'Label: NOT Healthcare')
        $r.Refs[0].Orphan | Should -BeFalse
    }

    It 'reads grouped Sensitivetypes inside a nested group' {
        $leaf = '{"ConditionName":"ContentContainsSensitiveInformation","Value":[{"groups":[{"Operator":"Or","name":"Default","sensitivetypes":[{"id":"sit-a","name":"raw","confidencelevel":"Low"}]}]}]}'
        $r = Get-RenderedRule (ConvertTo-GroupJson 'And' (ConvertTo-GroupJson 'Or' $leaf))
        $r.Csv.Conditions | Should -Be 'SIT: SIT A (low confidence)'
    }
}

Describe 'Format-InstanceCount edge cases' {
    It 'returns null for an empty-string Min instead of throwing on the int cast' {
        InModuleScope PurviewDlpRender {
            Format-InstanceCount -Min '' -Max '5' | Should -BeNullOrEmpty
        }
    }
    It 'treats an empty-string Max as open-ended instead of coercing to 0' {
        InModuleScope PurviewDlpRender {
            Format-InstanceCount -Min '10' -Max '' | Should -Be '10+ instances'
        }
    }
    It 'still formats normal min/max pairs' {
        InModuleScope PurviewDlpRender {
            Format-InstanceCount -Min '1' -Max '50' | Should -Be '1-50 instances'
            Format-InstanceCount -Min '10' -Max '-1' | Should -Be '10+ instances'
        }
    }
}

Describe 'unattached rules are surfaced, not dropped' {
    BeforeAll {
        # A rule whose ParentPolicyName matches no exported policy must still appear in the
        # view (and therefore in every rendered output) - silently dropping it makes the
        # human outputs disagree with the JSON baseline.
        $policy     = [PSCustomObject]@{ Name = 'P'; Mode = 'Enable'; Enabled = $true; Priority = 0; Workload = 'Exchange' }
        $attached   = [PSCustomObject]@{ Name = 'R1'; ParentPolicyName = 'P'; Mode = 'Enable'; Priority = 0 }
        $unattached = [PSCustomObject]@{ Name = 'Ghost Rule'; ParentPolicyName = 'Deleted Policy'; Mode = 'Enable'; Priority = 0; BlockAccess = $true }
        $script:normWithGhost = [PSCustomObject]@{
            Policies         = @($policy)
            Rules            = @($attached, $unattached)
            ReferencedSits   = @()
            ReferencedLabels = @()
        }
        $script:ghostView = ConvertTo-DlpView -Normalised $script:normWithGhost
    }

    It 'exposes an UnattachedRules collection on the view' {
        $script:ghostView.PSObject.Properties.Name | Should -Contain 'UnattachedRules'
    }
    It 'is empty for the fixture (every rule has a matching policy)' {
        @($script:view.UnattachedRules).Count | Should -Be 0
    }
    It 'carries the dropped rule with its ParentPolicyName' {
        @($script:ghostView.UnattachedRules).Count | Should -Be 1
        $script:ghostView.UnattachedRules[0].Name | Should -Be 'Ghost Rule'
        $script:ghostView.UnattachedRules[0].ParentPolicyName | Should -Be 'Deleted Policy'
    }
    It 'interprets conditions/actions for unattached rules like any other rule' {
        ($script:ghostView.UnattachedRules[0].Actions -join "`n") | Should -Match 'Block access'
    }
    It 'does not also attach the ghost rule to a policy' {
        $allAttached = @($script:ghostView.Policies | ForEach-Object { $_.Rules } | ForEach-Object { $_.Name })
        $allAttached | Should -Not -Contain 'Ghost Rule'
    }
}

Describe 'policy scope renders location objects in plain terms' {
    BeforeAll {
        # Real Purview *Location values are rich objects, not strings. Render their DisplayName
        # (or Name), never the raw @{...} object dump.
        $policy = [PSCustomObject]@{
            Name     = 'P'
            Mode     = 'Enable'
            Enabled  = $true
            Priority = 0
            Workload = 'Exchange'
            ExchangeLocation          = @([PSCustomObject]@{ DisplayName = 'All'; Name = 'All'; Type = 'Tenant' })
            SharePointLocation        = @([PSCustomObject]@{ DisplayName = 'Finance Site'; Name = 'https://x.sharepoint.com/finance' })
            ExchangeLocationException = @([PSCustomObject]@{ DisplayName = 'Execs'; Name = 'execs@x.com' })
        }
        $rule = [PSCustomObject]@{ Name = 'R'; ParentPolicyName = 'P'; Mode = 'Enable'; Priority = 0; BlockAccess = $true }
        $norm = [PSCustomObject]@{ Policies = @($policy); Rules = @($rule); ReferencedSits = @(); ReferencedLabels = @() }
        $script:scope = (ConvertTo-DlpView -Normalised $norm).Policies[0].Scope
    }

    It 'renders DisplayName for included locations, not the object dump' {
        $script:scope.Included | Should -Contain 'ExchangeLocation: All'
        $script:scope.Included | Should -Contain 'SharePointLocation: Finance Site'
    }
    It 'renders excluded locations the same way' {
        $script:scope.Excluded | Should -Contain 'ExchangeLocationException: Execs'
    }
    It 'never emits a raw hashtable dump' {
        (($script:scope.Included + $script:scope.Excluded) -join "`n") | Should -Not -Match '@\{'
    }
}

Describe 'condition lines suppress empty keyword/extension fields' {
    It 'omits an empty File extensions line' {
        $rule = [PSCustomObject]@{
            Name = 'R'; ParentPolicyName = 'P'; Mode = 'Enable'; Priority = 0
            ContentContainsSensitiveInformation = @([PSCustomObject]@{ Name = 'Credit Card Number'; id = 'sit-cc' })
            ContentExtensionMatchesWords = @()   # present but empty
            ContentMatchesKeywords       = @()
        }
        $policy = [PSCustomObject]@{ Name = 'P'; Mode = 'Enable'; Enabled = $true; Priority = 0; Workload = 'Exchange' }
        $norm = [PSCustomObject]@{ Policies = @($policy); Rules = @($rule); ReferencedSits = @(); ReferencedLabels = @() }
        $conds = (ConvertTo-DlpView -Normalised $norm).Policies[0].Rules[0].Conditions -join "`n"
        $conds | Should -Match 'Credit Card Number'
        $conds | Should -Not -Match 'File extensions:'
        $conds | Should -Not -Match 'Keywords:'
    }
}

Describe 'rule actions cover endpoint restrictions and alerts' {
    It 'renders one line per EndpointDlpRestriction and never reports (no actions)' {
        $rule = [PSCustomObject]@{
            Name = 'R'; ParentPolicyName = 'P'; Mode = 'Enable'; Priority = 0
            EndpointDlpRestrictions = @(
                [PSCustomObject]@{ setting = 'Print';     value = 'Warn' },
                [PSCustomObject]@{ setting = 'CopyPaste'; value = 'Block' }
            )
            GenerateAlert = @('true')
        }
        $policy = [PSCustomObject]@{ Name = 'P'; Mode = 'Enable'; Enabled = $true; Priority = 0; Workload = 'Endpoint' }
        $norm = [PSCustomObject]@{ Policies = @($policy); Rules = @($rule); ReferencedSits = @(); ReferencedLabels = @() }
        $joined = ((ConvertTo-DlpView -Normalised $norm).Policies[0].Rules[0].Actions) -join "`n"
        $joined | Should -Match 'Endpoint restriction: Print = Warn'
        $joined | Should -Match 'Endpoint restriction: CopyPaste = Block'
        $joined | Should -Match 'Generate alert'
        $joined | Should -Not -Match '\(no actions\)'
    }
    It 'renders alert recipients when GenerateAlert carries addresses' {
        $rule = [PSCustomObject]@{
            Name = 'R'; ParentPolicyName = 'P'; Mode = 'Enable'; Priority = 0
            GenerateAlert = @('a@b.com', 'c@d.com')
        }
        $policy = [PSCustomObject]@{ Name = 'P'; Mode = 'Enable'; Enabled = $true; Priority = 0; Workload = 'Endpoint' }
        $norm = [PSCustomObject]@{ Policies = @($policy); Rules = @($rule); ReferencedSits = @(); ReferencedLabels = @() }
        $joined = ((ConvertTo-DlpView -Normalised $norm).Policies[0].Rules[0].Actions) -join "`n"
        $joined | Should -Match 'Alert to: a@b\.com, c@d\.com'
        $joined | Should -Not -Match 'Generate alert'
    }
}

Describe 'rule grouping' {
    BeforeAll {
        function Get-TestRule {
            param([string] $Name, $Parent, [int] $Priority = 0)
            [PSCustomObject]@{ Name = $Name; ParentPolicyName = $Parent; Priority = $Priority }
        }
    }

    It 'groups by parent name without regard to case and keeps the sort order' {
        $view = ConvertTo-DlpView -Normalised ([PSCustomObject]@{
            Policies = @(
                [PSCustomObject]@{ Name = 'Beta'; Priority = 1 }
                [PSCustomObject]@{ Name = 'Alpha'; Priority = 0 }
                [PSCustomObject]@{ Name = 'Empty'; Priority = 2 }
            )
            Rules    = @(
                Get-TestRule -Name 'b2' -Parent 'BETA' -Priority 1
                Get-TestRule -Name 'a1' -Parent 'alpha'
                Get-TestRule -Name 'b1' -Parent 'Beta'
                Get-TestRule -Name 'ghost' -Parent 'Missing'
                Get-TestRule -Name 'null parent' -Parent $null
                [PSCustomObject]@{ Name = 'no parent property' }
            )
        })
        $view.Policies.Name | Should -Be @('Alpha', 'Beta', 'Empty')
        $view.Policies[0].Rules.Name | Should -Be 'a1'
        $view.Policies[1].Rules.Name | Should -Be @('b1', 'b2')
        @($view.Policies[2].Rules).Count | Should -Be 0
        $view.UnattachedRules.Name | Should -Be @('null parent', 'ghost', 'no parent property')
    }

    It 'treats every rule as unattached when there are no policies' {
        $view = ConvertTo-DlpView -Normalised ([PSCustomObject]@{
            Policies = @()
            Rules    = @(Get-TestRule -Name 'r' -Parent 'P')
        })
        @($view.Policies).Count | Should -Be 0
        $view.UnattachedRules.Name | Should -Be 'r'
    }

    It 'reads each parent name once per rule' {
        Mock -ModuleName PurviewDlpRender Get-RuleParentPolicyName { $Rule.ParentPolicyName }
        $norm = [PSCustomObject]@{
            Policies = @(1..10 | ForEach-Object { [PSCustomObject]@{ Name = "P$_"; Priority = $_ } })
            Rules    = @(1..40 | ForEach-Object { Get-TestRule -Name "R$_" -Parent "P$(1 + $_ % 10)" })
        }
        $view = ConvertTo-DlpView -Normalised $norm
        @($view.Policies | ForEach-Object { $_.Rules }).Count | Should -Be 40
        Should -Invoke -ModuleName PurviewDlpRender Get-RuleParentPolicyName -Times 40 -Exactly
    }
}
