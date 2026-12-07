# Uso: .\generate-traffic.ps1 -BaseUrl http://<alb_dns_name> [-Mode ok|notfound] [-Count 200]
# ok       -> GET /rest/health (200)
# notfound -> GET a short URL inexistente (404, no cuenta contra el SLO)
param(
    [Parameter(Mandatory = $true)][string]$BaseUrl,
    [ValidateSet('ok', 'notfound')][string]$Mode = 'ok',
    [int]$Count = 200
)

$path = if ($Mode -eq 'ok') { '/rest/health' } else { "/no-existe-$([DateTimeOffset]::UtcNow.ToUnixTimeSeconds())" }
$codes = @{}
1..$Count | ForEach-Object {
    try { $code = [int](Invoke-WebRequest -Uri "$BaseUrl$path" -UseBasicParsing -ErrorAction Stop).StatusCode }
    catch { $code = [int]$_.Exception.Response.StatusCode }
    $codes[$code] = 1 + [int]$codes[$code]
    Start-Sleep -Milliseconds 200
}
$codes.GetEnumerator() | Sort-Object Name | Format-Table Name, Value -AutoSize
