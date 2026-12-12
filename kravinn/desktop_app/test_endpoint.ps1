$r = Invoke-RestMethod -Uri 'http://127.0.0.1:8080/project' -Method Get
$pc = $r.pendingCommands
Write-Host "pendingCommands count: $($pc.Count)"
foreach ($c in $pc) {
    Write-Host "  CMD: $($c.command) | STATUS: $($c.status) | ID: $($c.id)"
}
if ($pc.Count -eq 0) {
    Write-Host "NO PENDING COMMANDS IN RESPONSE - this is the bug"
}
