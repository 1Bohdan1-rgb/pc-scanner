<#
    One fault, one penalty. Pure (no PC reads): runs on the finished scan results.

    A check that knows WHAT a finding is about puts it on its card as Evidence: one item per thing it reports.
      disk     @{ Type = 'disk';    Disk = '0' }                         disk number (= Get-PhysicalDisk DeviceId)
      crash    @{ Type = 'crash';   Time; Code; Family; Disk }           one blue screen: event time + stop code;
                                                                         Family from the stop code; Disk only when
                                                                         the PC has exactly one disk
      dump     @{ Type = 'dump';    Time; Code }                          one minidump file
      whea     @{ Type = 'whea';    Time; Id }                            one WHEA-Logger event
      memtest  @{ Type = 'memtest'; Time }                                a failed Windows Memory Diagnostic
      service  @{ Type = 'service'; Name }                                one stopped service
      device   @{ Type = 'device';  Key }                                 one device (Get-DeviceCardId of its DeviceID)
      store    @{ Type = 'store' }                                         the Windows component store (there is one): its
                                                                         damage, and an update that fails on it (dead end)
      self     @{ Type = 'self' }                                         something on the card that has NO key

    Every item is resolved to its ROOT CAUSE, by exact keys only:
      disk N                                  -> disk:N
      blue screen of a storage stop code, on a PC with one disk N           -> disk:N
      blue screen of a hardware stop code, a fatal WHEA (18) at the same start (hardware.wheaCrashMinutes) -> that WHEA
      other blue screen                       -> crash:<time>|<stop code>
      minidump with the stop code of a blue screen at the same time (stability.dumpMatchMinutes) -> that blue screen's root
      WHEA memory error (47) before a failed memory test                    -> memory:<test time>
      other WHEA event                        -> whea:<time>|<id>
      failed memory test                      -> memory:<test time>
      service -> service:<name>;   device -> device:<key>;   store -> store:component;   self -> self:<card id> (never shared)

    Only cards that cost points (Critical / Warning) take part. Most serious first (Critical, then the card with
    the most causes): a card keeps its penalty unless EVERY cause on it is already on a card that kept one - then it is
    "related" (RelatedTo = that card's Id): still shown, buttons and all, but counted 0. A card without Evidence is
    never related, and a card with an unmatched item never makes another one related: no key, no merge (better
    counted twice than a real problem hidden).
#>

$script:RelatedMatch = @{
    WheaCrashMinutes = 30      # fatal WHEA 18 and the blue screen are both written at the next start, minutes apart
    DumpMatchMinutes = 15      # same window the blue screen card uses to find the dump of a crash (Get-BsodCulprit)
}

function ConvertTo-StopCode32 {
    param($Code)
    $text = [string]$Code
    if ($text -notmatch '^0x([0-9A-Fa-f]{1,16})$') { return $null }
    [uint64]::Parse($Matches[1], 'HexNumber') -band 0x0FFFFFFF      # 0x1000007E = 0x7E, as the blue screen card reads it
}

function Get-EvidenceTicks { param($Time) if ($Time -is [datetime]) { $Time.Ticks } else { $null } }

# The root-cause key of one evidence item; $Pool = every item of every card (some roots need another card's item).
function Resolve-EvidenceRoot {
    param([Parameter(Mandatory)]$Item, [object[]]$Pool = @(), [string]$CardId)
    $self = "self:$CardId"
    switch ([string]$Item.Type) {
        'disk' { if ([string]$Item.Disk -ne '') { return "disk:$($Item.Disk)" }; return $self }
        'service' { if ([string]$Item.Name) { return "service:$(([string]$Item.Name).ToLowerInvariant())" }; return $self }
        'device' { if ([string]$Item.Key) { return "device:$($Item.Key)" }; return $self }
        'store' { return 'store:component' }
        'memtest' { $t = Get-EvidenceTicks $Item.Time; if ($null -ne $t) { return "memory:$t" }; return $self }
        'whea' {
            $t = Get-EvidenceTicks $Item.Time
            if ($null -eq $t) { return $self }
            if ([int]$Item.Id -eq 47) {
                $test = @($Pool | Where-Object { [string]$_.Type -eq 'memtest' -and $_.Time -is [datetime] -and $_.Time -gt $Item.Time } | Sort-Object Time)[0]
                if ($test) { return "memory:$($test.Time.Ticks)" }
            }
            return "whea:$t|$([int]$Item.Id)"
        }
        'crash' {
            $t = Get-EvidenceTicks $Item.Time
            $code = ConvertTo-StopCode32 $Item.Code
            if ($null -eq $t -or $null -eq $code) { return $self }
            if ([string]$Item.Family -eq 'storage' -and [string]$Item.Disk -ne '') { return "disk:$($Item.Disk)" }
            if ([string]$Item.Family -eq 'hardware') {
                $fatal = @($Pool | Where-Object {
                        [string]$_.Type -eq 'whea' -and [int]$_.Id -eq 18 -and $_.Time -is [datetime] -and
                        [math]::Abs(($_.Time - $Item.Time).TotalMinutes) -le $script:RelatedMatch.WheaCrashMinutes
                    } | Sort-Object { [math]::Abs(($_.Time - $Item.Time).TotalMinutes) })[0]
                if ($fatal) { return "whea:$($fatal.Time.Ticks)|18" }
            }
            return "crash:$t|$code"
        }
        'dump' {
            $code = ConvertTo-StopCode32 $Item.Code
            if (-not ($Item.Time -is [datetime]) -or $null -eq $code) { return $self }
            $crash = @($Pool | Where-Object {
                    [string]$_.Type -eq 'crash' -and $_.Time -is [datetime] -and (ConvertTo-StopCode32 $_.Code) -eq $code -and
                    [math]::Abs(($_.Time - $Item.Time).TotalMinutes) -le $script:RelatedMatch.DumpMatchMinutes
                } | Sort-Object { [math]::Abs(($_.Time - $Item.Time).TotalMinutes) })[0]
            if ($crash) { return Resolve-EvidenceRoot -Item $crash -Pool $Pool -CardId $CardId }
            return "dump:$($Item.Time.Ticks)|$code"
        }
    }
    $self
}

# Id -> Id of the card it is related to (only the related ones). Pure.
function Get-RelatedFindings {
    param([AllowEmptyCollection()][AllowNull()][object[]]$Results)
    $related = @{}
    $cards = @($Results | Where-Object { $_ -and $_.Severity -in 'Critical', 'Warning' })
    $withEvidence = @($cards | Where-Object { $_.PSObject.Properties['Evidence'] -and @($_.Evidence | Where-Object { $_ }).Count })
    if ($withEvidence.Count -lt 2) { return $related }
    $pool = @($withEvidence | ForEach-Object { @($_.Evidence | Where-Object { $_ }) })
    $entries = @(for ($i = 0; $i -lt $withEvidence.Count; $i++) {
            $card = $withEvidence[$i]
            $roots = @(@($card.Evidence | Where-Object { $_ }) | ForEach-Object { Resolve-EvidenceRoot -Item $_ -Pool $pool -CardId ([string]$card.Id) } | Select-Object -Unique)
            [pscustomobject]@{ Card = $card; Roots = $roots; Rank = $(if ($card.Severity -eq 'Critical') { 0 } else { 1 }); Order = $i }
        })
    $owner = @{}      # root -> Id of the card that keeps the penalty for it
    foreach ($e in @($entries | Sort-Object Rank, @{ Expression = { $_.Roots.Count }; Descending = $true }, Order)) {
        $covered = @($e.Roots | Where-Object { $owner.ContainsKey($_) })
        if ($e.Roots.Count -and $covered.Count -eq $e.Roots.Count) {
            $related[[string]$e.Card.Id] = $owner[$covered[0]]
            continue
        }
        # a card with something unmatched on it keeps its penalty, but never makes another card "related": its points
        # may be for that other, unknown thing
        if (@($e.Roots | Where-Object { $_ -like 'self:*' }).Count) { continue }
        foreach ($root in $e.Roots) { if (-not $owner.ContainsKey($root)) { $owner[$root] = [string]$e.Card.Id } }
    }
    $related
}

# Marks the related cards (RelatedTo = Id of the card that carries the penalty) for the list; returns the results.
function Set-RelatedFindings {
    param([AllowEmptyCollection()][AllowNull()][object[]]$Results)
    $related = Get-RelatedFindings -Results $Results
    foreach ($r in @($Results | Where-Object { $_ })) {
        $value = if ($related.ContainsKey([string]$r.Id)) { $related[[string]$r.Id] } else { $null }
        $r | Add-Member -NotePropertyName RelatedTo -NotePropertyValue $value -Force
    }
    $Results
}
