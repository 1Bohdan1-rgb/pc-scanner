<#
    Data collection for the "Audio, camera and microphone" check. Read-only, BACKGROUND worker.
    Audio endpoints come from Windows' Core Audio API (the only place that knows the default device, its
    volume and mute state); the small C# reader below only READS - it never sets volume, mute or defaults.
    Camera: Plug and Play devices of the classes Camera / Image. Privacy: CapabilityAccessManager consent.
#>

$script:AudioReaderCode = @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
namespace PCScannerAudio {
    [ComImport, Guid("BCDE0395-E52F-467C-8E3D-C4579291692E")] class MMDeviceEnumeratorCom { }
    [Guid("A95664D2-9614-4F35-A746-DE8DB63617E6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IMMDeviceEnumerator {
        [PreserveSig] int EnumAudioEndpoints(int dataFlow, int stateMask, out IMMDeviceCollection devices);
        [PreserveSig] int GetDefaultAudioEndpoint(int dataFlow, int role, out IMMDevice device);
    }
    [Guid("0BD7A1BE-7A1A-44DB-8397-CC5392387B5E"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IMMDeviceCollection {
        [PreserveSig] int GetCount(out int count);
        [PreserveSig] int Item(int index, out IMMDevice device);
    }
    [Guid("D666063F-1587-4E43-81F1-B948E807363F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IMMDevice {
        [PreserveSig] int Activate(ref Guid iid, int clsCtx, IntPtr activationParams, [MarshalAs(UnmanagedType.IUnknown)] out object iface);
        [PreserveSig] int OpenPropertyStore(int access, out IPropertyStore store);
        [PreserveSig] int GetId([MarshalAs(UnmanagedType.LPWStr)] out string id);
        [PreserveSig] int GetState(out int state);
    }
    [Guid("886d8eeb-8cf2-4446-8d02-cdba1dbdcf99"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IPropertyStore {
        [PreserveSig] int GetCount(out int count);
        [PreserveSig] int GetAt(int index, out PropertyKey key);
        [PreserveSig] int GetValue(ref PropertyKey key, out PropVariant value);
    }
    [StructLayout(LayoutKind.Sequential)] struct PropertyKey { public Guid FormatId; public int PropertyId; }
    [StructLayout(LayoutKind.Sequential)] struct PropVariant { public ushort Type; public ushort R1; public ushort R2; public ushort R3; public IntPtr P1; public IntPtr P2; }
    [Guid("5CDF2C82-841E-4546-9722-0CF74078229A"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IAudioEndpointVolume {
        [PreserveSig] int RegisterControlChangeNotify(IntPtr notify);
        [PreserveSig] int UnregisterControlChangeNotify(IntPtr notify);
        [PreserveSig] int GetChannelCount(out int count);
        [PreserveSig] int SetMasterVolumeLevel(float level, ref Guid context);
        [PreserveSig] int SetMasterVolumeLevelScalar(float level, ref Guid context);
        [PreserveSig] int GetMasterVolumeLevel(out float level);
        [PreserveSig] int GetMasterVolumeLevelScalar(out float level);
        [PreserveSig] int SetChannelVolumeLevel(int channel, float level, ref Guid context);
        [PreserveSig] int SetChannelVolumeLevelScalar(int channel, float level, ref Guid context);
        [PreserveSig] int GetChannelVolumeLevel(int channel, out float level);
        [PreserveSig] int GetChannelVolumeLevelScalar(int channel, out float level);
        [PreserveSig] int SetMute([MarshalAs(UnmanagedType.Bool)] bool mute, ref Guid context);
        [PreserveSig] int GetMute([MarshalAs(UnmanagedType.Bool)] out bool mute);
    }
    public class Endpoint {
        public string Name; public int Flow; public int State; public bool IsDefault; public int VolumePercent = -1; public int Muted = -1;
    }
    // READ-ONLY: lists endpoints, the default one per direction, and the default ones' volume / mute.
    // (The interface lists setters only because COM needs the full method order; they are never called.)
    public static class Audio {
        [DllImport("ole32.dll")] static extern int PropVariantClear(ref PropVariant value);
        static string FriendlyName(IMMDevice device) {
            IPropertyStore store;
            if (device.OpenPropertyStore(0, out store) != 0 || store == null) return null;
            PropertyKey key = new PropertyKey { FormatId = new Guid("a45c254e-df1c-4efd-8020-67d146a850e0"), PropertyId = 14 };
            PropVariant value;
            if (store.GetValue(ref key, out value) != 0) return null;
            string name = value.Type == 31 ? Marshal.PtrToStringUni(value.P1) : null;
            PropVariantClear(ref value);
            return name;
        }
        static string DefaultId(IMMDeviceEnumerator e, int flow) {
            IMMDevice device; string id = null;
            if (e.GetDefaultAudioEndpoint(flow, 1, out device) == 0 && device != null) device.GetId(out id);
            return id;
        }
        public static Endpoint[] List() {
            IMMDeviceEnumerator e = (IMMDeviceEnumerator)(new MMDeviceEnumeratorCom());
            List<Endpoint> result = new List<Endpoint>();
            for (int flow = 0; flow <= 1; flow++) {
                string defaultId = DefaultId(e, flow);
                IMMDeviceCollection devices;
                if (e.EnumAudioEndpoints(flow, 1 | 2 | 8, out devices) != 0) continue;
                int count; devices.GetCount(out count);
                for (int i = 0; i < count; i++) {
                    IMMDevice device; if (devices.Item(i, out device) != 0) continue;
                    string id; device.GetId(out id);
                    int state; device.GetState(out state);
                    Endpoint ep = new Endpoint { Name = FriendlyName(device), Flow = flow, State = state, IsDefault = id != null && id == defaultId };
                    if (ep.IsDefault) {
                        Guid iid = new Guid("5CDF2C82-841E-4546-9722-0CF74078229A"); object o;
                        if (device.Activate(ref iid, 23, IntPtr.Zero, out o) == 0) {
                            IAudioEndpointVolume v = (IAudioEndpointVolume)o; float level; bool mute;
                            if (v.GetMasterVolumeLevelScalar(out level) == 0) ep.VolumePercent = (int)Math.Round(level * 100);
                            if (v.GetMute(out mute) == 0) ep.Muted = mute ? 1 : 0;
                        }
                    }
                    result.Add(ep);
                }
            }
            return result.ToArray();
        }
    }
}
'@

# Flow: playback / recording. State 1 active, 2 disabled, 8 unplugged. VolumePercent / Muted only on the default ones.
function Get-AudioEndpoints {
    if (-not ('PCScannerAudio.Audio' -as [type])) { Add-Type -TypeDefinition $script:AudioReaderCode -Language CSharp -ErrorAction Stop }
    @([PCScannerAudio.Audio]::List() | ForEach-Object {
            [pscustomobject]@{ Name = [string]$_.Name; Flow = $(if ($_.Flow -eq 0) { 'playback' } else { 'recording' }); State = [int]$_.State
                IsDefault = [bool]$_.IsDefault; VolumePercent = [int]$_.VolumePercent; Muted = [int]$_.Muted }
        })
}

# Present cameras (classes Camera / Image) with their Device Manager error code (22 = disabled).
function Get-CameraDevices {
    @(Get-PnpDevice -Class Camera, Image -PresentOnly -ErrorAction SilentlyContinue | ForEach-Object {
            [pscustomobject]@{ Name = [string]$_.FriendlyName; Status = [string]$_.Status; Code = [int]$_.ConfigManagerErrorCode }
        })
}

# Windows privacy switches: device-wide (HKLM), apps and desktop apps of the user at the screen (Get-SignedInUser), company policy.
function Get-CapabilityConsent {
    param([ValidateSet('webcam', 'microphone')][string]$Capability, $User = (Get-SignedInUser))
    $base = "Software\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\$Capability"
    $read = { param($Path) try { [string](Get-ItemProperty -Path $Path -Name Value -ErrorAction Stop).Value } catch { $null } }
    $policyName = if ($Capability -eq 'webcam') { 'LetAppsAccessCamera' } else { 'LetAppsAccessMicrophone' }
    $policy = try { [int](Get-ItemProperty -Path 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\AppPrivacy' -Name $policyName -ErrorAction Stop).$policyName } catch { $null }
    [pscustomobject]@{
        Device      = & $read "HKLM:\$base"
        Apps        = & $read (Resolve-UserRegistryPath -Path "HKCU:\$base" -User $User)
        DesktopApps = & $read (Resolve-UserRegistryPath -Path "HKCU:\$base\NonPackaged" -User $User)
        Policy      = $policy           # 1 = forced on, 2 = forced off, empty = the user decides
    }
}

function Get-AudioFacts {
    $facts = [pscustomobject]@{ Services = @(); Endpoints = @(); Cameras = @(); Camera = $null; Microphone = $null; Errors = @{} }
    $facts.Services = @(foreach ($name in 'AudioEndpointBuilder', 'Audiosrv') {
            try { $s = Get-Service -Name $name -ErrorAction Stop; [pscustomobject]@{ Name = $name; Status = [string]$s.Status; StartType = [string]$s.StartType } }
            catch { [pscustomobject]@{ Name = $name; Status = 'Missing'; StartType = $null } }
        })
    # error texts can hold a path with the user name (a failed Add-Type names its file in %TEMP%): hidden, as in the other checks
    try { $facts.Endpoints = @(Get-AudioEndpoints) } catch { $facts.Errors['devices'] = Hide-UserText $_.Exception.Message }
    try { $facts.Cameras = @(Get-CameraDevices) } catch { $facts.Errors['camera'] = Hide-UserText $_.Exception.Message }
    try { $user = Get-SignedInUser; $facts.Camera = Get-CapabilityConsent -Capability webcam -User $user; $facts.Microphone = Get-CapabilityConsent -Capability microphone -User $user }
    catch { $facts.Errors['privacy'] = Hide-UserText $_.Exception.Message }
    return $facts
}
