BeforeAll {
    $modulePath = Join-Path $PSScriptRoot '..' 'src' 'PurviewDlpExport.psd1'
    Import-Module $modulePath -Force
    Import-Module (Join-Path $PSScriptRoot '..' 'src' 'PurviewDlpRender.psm1') -Force

    # The Purview cmdlets do not exist off-tenant. Define global stubs so Pester can mock them
    # in the module's scope. CmdletBinding lets the module's -ErrorAction Stop bind; the module
    # passes no other parameters (catalogues are bulk-fetched, never queried per id).
    function global:Get-DlpCompliancePolicy { [CmdletBinding()] param() }
    function global:Get-DlpComplianceRule { [CmdletBinding()] param() }
    function global:Get-DlpSensitiveInformationType { [CmdletBinding()] param() }
    function global:Get-Label { [CmdletBinding()] param() }
}

AfterAll { # codespell:ignore
    Remove-Item -Path function:global:Get-DlpCompliancePolicy -ErrorAction SilentlyContinue
    Remove-Item -Path function:global:Get-DlpComplianceRule -ErrorAction SilentlyContinue
    Remove-Item -Path function:global:Get-DlpSensitiveInformationType -ErrorAction SilentlyContinue
    Remove-Item -Path function:global:Get-Label -ErrorAction SilentlyContinue
}

Describe 'Get-DlpInventory reference resolution' {
    BeforeEach {
        Mock -ModuleName PurviewDlpExport Get-DlpCompliancePolicy {
            @([PSCustomObject]@{ Name = 'P1' })
        }
        Mock -ModuleName PurviewDlpExport Get-DlpComplianceRule {
            @(
                [PSCustomObject]@{
                    Name             = 'R1'
                    ParentPolicyName = 'P1'
                    ContentContainsSensitiveInformation = @(
                        [PSCustomObject]@{ id = 'sit-1' },
                        [PSCustomObject]@{ id = 'sit-2' }
                    )
                    HasSensitiveInformation = @(
                        [PSCustomObject]@{ id = 'label-1'; type = 'label' }
                    )
                }
            )
        }
        Mock -ModuleName PurviewDlpExport Get-DlpSensitiveInformationType {
            @(
                [PSCustomObject]@{ Id = 'sit-1'; Name = 'Credit Card Number' },
                [PSCustomObject]@{ Id = 'sit-2'; Name = 'AWS Access Key' }
            )
        }
        Mock -ModuleName PurviewDlpExport Get-Label {
            @(
                [PSCustomObject]@{
                    Guid        = 'label-1'
                    ImmutableId = 'label-1'
                    Name        = 'HC'
                    DisplayName = 'Highly Confidential'
                }
            )
        }
    }

    It 'fetches the SIT catalogue once in bulk, not per referenced id' {
        $null = Get-DlpInventory
        Should -Invoke -ModuleName PurviewDlpExport Get-DlpSensitiveInformationType -Times 1 -Exactly
    }

    It 'fetches the label catalogue once in bulk, not per referenced id' {
        $null = Get-DlpInventory
        Should -Invoke -ModuleName PurviewDlpExport Get-Label -Times 1 -Exactly
    }

    It 'resolves a SIT referenced only inside a nested condition group' {
        Mock -ModuleName PurviewDlpExport Get-DlpComplianceRule {
            $leaf = '{"ConditionName":"ContentContainsSensitiveInformation","Value":[{"id":"sit-2"}]}'
            @([PSCustomObject]@{
                    Name             = 'R1'
                    ParentPolicyName = 'P1'
                    AdvancedRule     = '{"Condition":{"Operator":"And","SubConditions":[{"Operator":"Or","SubConditions":[' + $leaf + ']}]}}'
                })
        }
        $inv = Get-DlpInventory
        @($inv.ReferencedSits).Count | Should -Be 1
        $inv.ReferencedSits[0].Name | Should -Be 'AWS Access Key'
    }

    It 'keeps the name of a trainable classifier, which the SIT catalogue does not contain' {
        Mock -ModuleName PurviewDlpExport Get-DlpComplianceRule {
            $leaf = '{"ConditionName":"ContentContainsSensitiveInformation","Value":[{"Groups":[{"Sensitivetypes":[' +
                '{"Id":"ml-1","Name":"@","Classifiertype":"MLModel"}]}]}]}'
            # Names differ per rule: the result must not depend on the order rules arrive in.
            foreach ($name in 'Resumes', 'Zed', '') {
                [PSCustomObject]@{
                    Name             = "R-$name"
                    ParentPolicyName = 'P1'
                    AdvancedRule     = '{"Condition":{"Operator":"And","SubConditions":[' + $leaf.Replace('@', $name) + ']}}'
                }
            }
        }
        $inv = Get-DlpInventory
        $inv.ReferencedSits[0].Name | Should -Be 'Resumes'
        (ConvertTo-NormalisedBaseline -Inventory $inv).Normalised.Rules[0].ContentContainsSensitiveInformation[0].Name | Should -Be 'Resumes'
    }

    It 'resolves referenced SIT names from the catalogue' {
        $inv = Get-DlpInventory
        $byId = @{}
        foreach ($s in $inv.ReferencedSits) { $byId[$s.Id] = $s.Name }
        $byId['sit-1'] | Should -Be 'Credit Card Number'
        $byId['sit-2'] | Should -Be 'AWS Access Key'
    }

    It 'resolves referenced label names to DisplayName' {
        $inv = Get-DlpInventory
        @($inv.ReferencedLabels).Count | Should -Be 1
        $inv.ReferencedLabels[0].Name | Should -Be 'Highly Confidential'
    }

    It 'records a referenced id missing from the catalogue as a true orphan (Name = null)' {
        Mock -ModuleName PurviewDlpExport Get-DlpComplianceRule {
            @(
                [PSCustomObject]@{
                    Name             = 'R1'
                    ParentPolicyName = 'P1'
                    ContentContainsSensitiveInformation = @(
                        [PSCustomObject]@{ id = 'sit-gone' }
                    )
                    HasSensitiveInformation = $null
                }
            )
        }
        $inv = Get-DlpInventory
        @($inv.ReferencedSits).Count | Should -Be 1
        $inv.ReferencedSits[0].Id | Should -Be 'sit-gone'
        $inv.ReferencedSits[0].Name | Should -BeNullOrEmpty
    }

    It 'marks only references missing from the catalogue as orphans, in the JSON and the view model: <Shape>' -TestCases @(
        @{ Shape = 'top-level condition'; Index = 0; Not = '' }
        @{ Shape = 'nested NOT group'; Index = 1; Not = 'NOT ' }
        @{ Shape = 'inline references'; Index = 2; Not = '' }
    ) {
        Mock -ModuleName PurviewDlpExport Get-DlpComplianceRule {
            $items = '{"id":"sit-1","name":"raw"},{"id":"sit-gone","name":"raw"},{"Groups":[{"Labels":[' +
                '{"Id":"label-1","Name":"label-1","Type":"Sensitivity"},{"Id":"label-gone","Name":"label-gone","Type":"Sensitivity"}],' +
                '"Sensitivetypes":[{"Id":"ml-1","Name":"Resumes","Classifiertype":"MLModel"}]}]}'
            $leaf = '{"ConditionName":"ContentContainsSensitiveInformation","Value":[' + $items + ']}'
            @(
                [PSCustomObject]@{ Name = 'R1-top'; ParentPolicyName = 'P1'
                    AdvancedRule = '{"Condition":{"Operator":"And","SubConditions":[' + $leaf + ']}}' }
                [PSCustomObject]@{ Name = 'R2-nested'; ParentPolicyName = 'P1'
                    AdvancedRule = '{"Condition":{"Operator":"And","SubConditions":[{"Operator":"Not","SubConditions":[' + $leaf + ']}]}}' }
                [PSCustomObject]@{ Name = 'R3-inline'; ParentPolicyName = 'P1'
                    ContentContainsSensitiveInformation = @(
                        [PSCustomObject]@{ id = 'sit-1'; name = 'Credit Card Number' }
                        [PSCustomObject]@{ id = 'sit-gone'; name = 'Stale SIT' }
                        [PSCustomObject]@{ id = 'ml-2'; name = 'Source code'; classifiertype = 'MLModel' }
                    )
                    HasSensitiveInformation = @(
                        [PSCustomObject]@{ id = 'label-1'; name = 'Highly Confidential'; type = 'label' }
                        [PSCustomObject]@{ id = 'label-gone'; name = 'Stale label'; type = 'label' }
                    ) }
            )
        }
        $norm = (ConvertTo-NormalisedBaseline -Inventory (Get-DlpInventory)).Normalised
        $json = Export-DlpBaselineJson -Normalised $norm -OutDir $TestDrive -Tenant 't' -StrippedFields 'ETag' -DateStamp '20260101' -RunnerUpn 'a@example.com'
        $view = ConvertTo-DlpView -Normalised $norm
        $rule = (Get-Content $json.JsonPath -Raw | ConvertFrom-Json).Rules[$Index]
        $refs = @($rule.ContentContainsSensitiveInformation) + @($rule.HasSensitiveInformation)
        $refs.Count | Should -Be 5
        @($refs | Where-Object { $_.Orphan } | ForEach-Object { $_.Id }) | Should -Be @('sit-gone', 'label-gone')
        @($refs | Where-Object { $_.PSObject.Properties['Negated'] }).Count | Should -Be $(if ($Not) { 5 } else { 0 })
        @($view.Policies[0].Rules[$Index].Conditions | Where-Object { $_ -like '*<orphan id=*' }) |
            Should -Be @("SIT: $Not<orphan id=sit-gone>", "Label: $Not<orphan id=label-gone>")
    }

    It 'propagates a SIT catalogue fetch failure instead of silently recording orphans' {
        # A transient failure must abort the run: swallowing it would emit a baseline whose
        # bytes differ from a healthy run, masquerading as a tenant config change.
        Mock -ModuleName PurviewDlpExport Get-DlpSensitiveInformationType { throw 'transient failure' }
        { Get-DlpInventory } | Should -Throw '*transient failure*'
    }

    It 'propagates a label catalogue fetch failure instead of silently recording orphans' {
        Mock -ModuleName PurviewDlpExport Get-Label { throw 'transient failure' }
        { Get-DlpInventory } | Should -Throw '*transient failure*'
    }
}
