<#
.SYNOPSIS
  Compara os grupos do Entra ID (AD) de dois usuarios, via az CLI + Microsoft Graph.
  Somente leitura.

.NOTES
  Uso: edite o bloco CONFIG abaixo, abra no PowerShell ISE e aperte F5.
  Pre requisitos: az CLI e login ativo (az login). A conta precisa conseguir ler
  membership de outros usuarios no diretorio (padrao para membros do tenant).
  Se os dois usuarios estiverem em tenants diferentes, preencha $TenantAntigo e $TenantNovo
  e faca antes: az login --tenant <id> (uma vez para cada tenant).
#>

# ===================== CONFIG: edite aqui =====================
$UsuarioAntigo    = 'COLOQUE_O_UPN_ANTIGO'      # ex: old.user@example.com
$UsuarioNovo      = 'COLOQUE_O_UPN_NOVO'        # ex: new.user@example.com
$TenantAntigo     = ''                          # opcional, so se forem tenants diferentes
$TenantNovo       = ''                          # opcional
$Transitivo       = $true                       # $true inclui grupos herdados (grupo dentro de grupo)
$SomenteSeguranca = $true                       # $true ignora listas de distribuicao e M365 sem seguranca
$FiltroNome       = ''                          # regex no nome do grupo, ex: 'sre|pim|rancher|datadog'
$SaidaCsv         = ''                          # ex: 'C:\Temp\diff-entra.csv' (vazio = nao gera)
# ==============================================================

if (($UsuarioAntigo + $UsuarioNovo) -match 'COLOQUE_') {
    throw 'Preencha o bloco CONFIG no topo do script antes de rodar.'
}

# SSL corporativo
$env:AZURE_CLI_DISABLE_CONNECTION_VERIFICATION = 1
$env:PYTHONHTTPSVERIFY = 0
$ErrorActionPreference = 'Continue'

function Invoke-Graph {
    param([string]$Url, [string]$Tenant)
    if (-not $Tenant) {
        $raw = & az rest --method get --url $Url -o json 2>$null
        if ($LASTEXITCODE -ne 0 -or -not $raw) { return $null }
        return (($raw | Where-Object { $_ -notmatch '^(ERROR|WARNING):' }) -join "`n") | ConvertFrom-Json
    }
    # Tenant especifico: token do Graph naquele tenant (exige az login --tenant <id> antes)
    $tk = & az account get-access-token --resource https://graph.microsoft.com --tenant $Tenant --query accessToken -o tsv 2>$null
    if ($LASTEXITCODE -ne 0 -or -not $tk) { return $null }
    [System.Net.ServicePointManager]::ServerCertificateValidationCallback = { $true }
    try { return Invoke-RestMethod -Method Get -Uri $Url -Headers @{ Authorization = "Bearer $tk" } }
    catch { return $null }
}

function Get-GruposEntra {
    param([string]$Upn, [string]$Tenant)

    $rel = if ($Transitivo) { 'transitiveMemberOf' } else { 'memberOf' }
    $url = 'https://graph.microsoft.com/v1.0/users/{0}/{1}/microsoft.graph.group?$select=id,displayName,securityEnabled,mailEnabled,groupTypes&$top=999' -f $Upn, $rel

    $grupos = @()
    while ($url) {
        $r = Invoke-Graph -Url $url -Tenant $Tenant
        if (-not $r) {
            if ($grupos.Count -eq 0) { return $null }
            Write-Host "Aviso: paginacao interrompida para $Upn, lista pode estar incompleta." -ForegroundColor Yellow
            break
        }
        $grupos += @($r.value)
        $url = $r.'@odata.nextLink'
    }

    if ($SomenteSeguranca) { $grupos = @($grupos | Where-Object { $_.securityEnabled }) }
    if ($FiltroNome)       { $grupos = @($grupos | Where-Object { $_.displayName -match $FiltroNome }) }
    return @($grupos | Sort-Object displayName)
}

$a = Get-GruposEntra -Upn $UsuarioAntigo -Tenant $TenantAntigo
$b = Get-GruposEntra -Upn $UsuarioNovo   -Tenant $TenantNovo

if ($null -eq $a) { Write-Host "Falha ao ler grupos de $UsuarioAntigo (usuario nao encontrado, sem permissao ou tenant diferente)." -ForegroundColor Red }
if ($null -eq $b) { Write-Host "Falha ao ler grupos de $UsuarioNovo (usuario nao encontrado, sem permissao ou tenant diferente)." -ForegroundColor Red }
if ($null -eq $a -or $null -eq $b) { return }

$idsA = @($a | ForEach-Object { $_.id })
$idsB = @($b | ForEach-Object { $_.id })

$soA   = @($a | Where-Object { $idsB -notcontains $_.id })
$soB   = @($b | Where-Object { $idsA -notcontains $_.id })
$comum = @($a | Where-Object { $idsB -contains $_.id })

Write-Host ''
Write-Host '=== Grupos do Entra ID ===' -ForegroundColor Cyan
Write-Host ("Antigo: {0} grupos | Novo: {1} grupos" -f $a.Count, $b.Count)
Write-Host ("Em comum: {0} | So no antigo: {1} | So no novo: {2}" -f $comum.Count, $soA.Count, $soB.Count)
Write-Host ("Transitivo: {0} | So seguranca: {1} | Filtro: '{2}'" -f $Transitivo, $SomenteSeguranca, $FiltroNome)

if ($soA.Count) {
    Write-Host "`n  FALTAM NO NOVO (existem so no antigo):" -ForegroundColor Yellow
    $soA | ForEach-Object { Write-Host ("    - {0}" -f $_.displayName) }
}
if ($soB.Count) {
    Write-Host "`n  SO NO NOVO:" -ForegroundColor DarkGray
    $soB | ForEach-Object { Write-Host ("    + {0}" -f $_.displayName) }
}

if ($SaidaCsv) {
    $linhas  = @($soA | ForEach-Object { [pscustomobject]@{ Situacao='FALTA_NO_NOVO'; Grupo=$_.displayName; Id=$_.id } })
    $linhas += @($soB | ForEach-Object { [pscustomobject]@{ Situacao='SO_NO_NOVO';    Grupo=$_.displayName; Id=$_.id } })
    $linhas += @($comum | ForEach-Object { [pscustomobject]@{ Situacao='EM_COMUM';    Grupo=$_.displayName; Id=$_.id } })
    $linhas | Export-Csv -Path $SaidaCsv -NoTypeInformation -Encoding UTF8
    Write-Host "`nCSV gravado em: $SaidaCsv"
}
