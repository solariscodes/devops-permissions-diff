<#
.SYNOPSIS
  Compara permissoes de dois usuarios no Azure DevOps (nivel de acesso, grupos, projetos)
  e, opcionalmente, atribuicoes de Azure RBAC.

.NOTES
  Uso: edite o bloco CONFIG abaixo, abra no PowerShell ISE e aperte F5.
  Pre requisitos: az CLI com extensao azure-devops (az extension add --name azure-devops)
  e login ativo (az login) com conta que enxergue os dois usuarios na org.
  Somente leitura. Nao altera nada.
#>

# ===================== CONFIG: edite aqui =====================
$UsuarioAntigo    = 'COLOQUE_O_UPN_ANTIGO'      # ex: old.user@example.com
$UsuarioNovo      = 'COLOQUE_O_UPN_NOVO'        # ex: new.user@example.com
$Org              = 'https://dev.azure.com/COLOQUE_A_ORG'
$IncluirAzureRbac = $false                      # $true tambem compara Azure RBAC (lento)
$SaidaCsv         = ''                          # ex: 'C:\Temp\diff.csv' (vazio = nao gera)
$OrigemGrupos     = 'vsts'                      # 'vsts' = so grupos do Azure DevOps (poucos)
                                                # 'aad'  = so grupos do Entra ID (muitos)
                                                # 'todas' = tudo
# ==============================================================

if (($UsuarioAntigo + $UsuarioNovo + $Org) -match 'COLOQUE_') {
    throw 'Preencha o bloco CONFIG no topo do script antes de rodar.'
}

# SSL corporativo (regra do projeto)
$env:AZURE_CLI_DISABLE_CONNECTION_VERIFICATION = 1
$env:PYTHONHTTPSVERIFY = 0
$ErrorActionPreference = 'Continue'

function Invoke-AzJson {
    param([string[]]$AzArgs)
    $raw = & az @AzArgs -o json 2>$null
    if ($LASTEXITCODE -ne 0 -or -not $raw) { return $null }
    $txt = ($raw | Where-Object { $_ -notmatch '^(ERROR|WARNING):' }) -join "`n"
    if (-not $txt.Trim()) { return $null }
    try { return $txt | ConvertFrom-Json } catch { return $null }
}

function Get-DadosUsuario {
    param([string]$Upn)

    $res = [ordered]@{
        Upn            = $Upn
        Encontrado     = $false
        Descriptor     = $null
        Licenca        = $null
        FonteLicenca   = $null
        Status         = $null
        UltimoAcesso   = $null
        Projetos       = @()
        Grupos         = @()
        Extensoes      = @()
        ContagemPorOrigem = ''
    }

    $u = Invoke-AzJson @('devops','user','show','--user',$Upn,'--org',$Org)
    if (-not $u) { return [pscustomobject]$res }

    $res.Encontrado   = $true
    $res.Descriptor   = $u.user.descriptor
    $res.Licenca      = $u.accessLevel.accountLicenseType
    $res.FonteLicenca = $u.accessLevel.licensingSource
    $res.Status       = $u.accessLevel.status
    $res.UltimoAcesso = $u.lastAccessedDate

    $res.Projetos = @($u.projectEntitlements | ForEach-Object {
        '{0} :: {1}' -f $_.projectRef.name, $_.group.displayName
    } | Sort-Object -Unique)

    $res.Extensoes = @($u.extensions | ForEach-Object { $_.id } | Sort-Object -Unique)

    # Grupos dos quais o usuario e membro (diretos e herdados via AAD)
    $m = Invoke-AzJson @('devops','security','group','membership','list',
                         '--id',$u.user.descriptor,'--relationship','memberof','--org',$Org)
    if ($m) {
        $todos = @($m.PSObject.Properties | ForEach-Object {
            $g = $_.Value
            $nome = if ($g.principalName) { $g.principalName } else { $g.displayName }
            [pscustomobject]@{ Origem = [string]$g.origin; Nome = $nome }
        })
        $res.ContagemPorOrigem = ($todos | Group-Object Origem | ForEach-Object { '{0}={1}' -f $_.Name, $_.Count }) -join ', '
        if ($OrigemGrupos -ne 'todas') { $todos = @($todos | Where-Object { $_.Origem -eq $OrigemGrupos }) }
        $res.Grupos = @($todos | ForEach-Object { '[{0}] {1}' -f $_.Origem, $_.Nome } | Sort-Object -Unique)
    }
    return [pscustomobject]$res
}

function Get-RbacUsuario {
    param([string]$Upn)
    $r = Invoke-AzJson @('role','assignment','list','--all','--assignee',$Upn,'--include-groups')
    if (-not $r) { return @() }
    return @($r | ForEach-Object { '{0} @ {1}' -f $_.roleDefinitionName, $_.scope } | Sort-Object -Unique)
}

function Show-Diff {
    param([string]$Titulo, [string[]]$A, [string[]]$B)
    $A = @($A | Where-Object { $_ }); $B = @($B | Where-Object { $_ })
    $soA   = @($A | Where-Object { $B -notcontains $_ })
    $soB   = @($B | Where-Object { $A -notcontains $_ })
    $comum = @($A | Where-Object { $B -contains $_ })

    Write-Host ''
    Write-Host ('=== {0} ===' -f $Titulo) -ForegroundColor Cyan
    Write-Host ('Em comum: {0} | So no antigo: {1} | So no novo: {2}' -f $comum.Count, $soA.Count, $soB.Count)
    if ($soA.Count) {
        Write-Host '  FALTAM NO NOVO (existem so no antigo):' -ForegroundColor Yellow
        $soA | ForEach-Object { Write-Host "    - $_" }
    }
    if ($soB.Count) {
        Write-Host '  SO NO NOVO:' -ForegroundColor DarkGray
        $soB | ForEach-Object { Write-Host "    + $_" }
    }

    $script:linhas += @($soA | ForEach-Object { [pscustomobject]@{ Categoria=$Titulo; Situacao='FALTA_NO_NOVO'; Item=$_ } })
    $script:linhas += @($soB | ForEach-Object { [pscustomobject]@{ Categoria=$Titulo; Situacao='SO_NO_NOVO';    Item=$_ } })
}

$script:linhas = @()

Write-Host "Org: $Org"
Write-Host "Antigo: $UsuarioAntigo"
Write-Host "Novo:   $UsuarioNovo"

$a = Get-DadosUsuario -Upn $UsuarioAntigo
$b = Get-DadosUsuario -Upn $UsuarioNovo

foreach ($x in @($a,$b)) {
    if (-not $x.Encontrado) {
        Write-Host ("`nUsuario nao encontrado na org (ou sem permissao de leitura): {0}" -f $x.Upn) -ForegroundColor Red
    }
}

Write-Host ''
Write-Host '=== Nivel de acesso ===' -ForegroundColor Cyan
$a, $b | Select-Object Upn, Licenca, FonteLicenca, Status, UltimoAcesso | Format-Table -AutoSize
Write-Host ('Grupos por origem (antes do filtro)  antigo: {0}  |  novo: {1}' -f $a.ContagemPorOrigem, $b.ContagemPorOrigem)
Write-Host ('Filtro de origem aplicado: {0}' -f $OrigemGrupos)

Show-Diff -Titulo 'Entitlements por projeto (projeto :: grupo)' -A $a.Projetos  -B $b.Projetos
Show-Diff -Titulo 'Grupos (memberof)'                            -A $a.Grupos    -B $b.Grupos
Show-Diff -Titulo 'Extensoes'                                    -A $a.Extensoes -B $b.Extensoes

if ($IncluirAzureRbac) {
    Write-Host "`nColetando Azure RBAC (pode demorar, varre todas as subscriptions)..." -ForegroundColor DarkGray
    Show-Diff -Titulo 'Azure RBAC (role @ escopo)' -A (Get-RbacUsuario $UsuarioAntigo) -B (Get-RbacUsuario $UsuarioNovo)
}

if ($SaidaCsv) {
    $script:linhas | Export-Csv -Path $SaidaCsv -NoTypeInformation -Encoding UTF8
    Write-Host "`nCSV gravado em: $SaidaCsv"
}
