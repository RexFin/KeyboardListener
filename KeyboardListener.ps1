# Standalone Windows PowerShell 5.1 script. No companion scripts are required.
# Visible search: .\KeyboardListener.ps1 -Window
# Search: Ctrl+Alt+minus or Shift+minus; type answer: Ctrl+key; stop: Ctrl+Alt+F12.
# Calendar data stays in memory. Ctrl+Alt+F12 deletes this script and its active session file.
param(
    [switch]$Worker, [switch]$Check, [switch]$SelfTest, [switch]$Login,
    [string]$Ip,
    [ValidateSet('http', 'https')][string]$Protocol = 'https',
    [ValidateRange(1, 65535)][int]$Port,
    [switch]$Window,
    [string]$WindowLogin = '',
    [SecureString]$WindowPassword = $null
)

$PlatLogin = ''
$PlatPassword = ''

$ErrorActionPreference = 'Stop'
if ($PSVersionTable.PSEdition -eq 'Core') { throw 'Use Windows PowerShell 5.1.' }
if ($Window -and ($Worker -or $Login -or $Check -or $SelfTest)) { throw 'Use -Window separately.' }
if (($WindowLogin -or $WindowPassword) -and -not $Window) { throw 'Window credentials require -Window.' }
if ($Window -and $Protocol -ne 'https') { throw 'Window search requires HTTPS.' }

function Test-CalendarAvailability([uri]$Address) {
    # Probe without credentials. Never follow redirects or disable TLS validation.
    $request = [Net.HttpWebRequest]::CreateHttp($Address)
    $request.Method = 'HEAD'
    $request.AllowAutoRedirect = $false
    $response = $null
    try {
        $pending = $request.BeginGetResponse($null, $null)
        if (-not $pending.AsyncWaitHandle.WaitOne(10000)) {
            $request.Abort()
            return $false
        }
        $response = $request.EndGetResponse($pending)
        return $true
    } catch [Net.WebException] {
        $response = $_.Exception.Response
        if ($response) { return ([int]$response.StatusCode -lt 500) }
        if ($_.Exception.Status -in @('TrustFailure','SecureChannelFailure')) {
            throw 'HTTPS certificate or TLS handshake failed. Check the server certificate.'
        }
        return $false
    } finally {
        if ($response) { $response.Close() }
        if ($pending) { $pending.AsyncWaitHandle.Close() }
    }
}
# Default website; use -Ip with optional -Protocol and -Port for a local server.
$CalendarBaseUrl = 'https://tau.c-platonus.kz'
if ($PSBoundParameters.ContainsKey('Ip')) {
    $parsedIp = $null
    if (-not [Net.IPAddress]::TryParse($Ip, [ref]$parsedIp)) {
        throw 'Ip must be an IP address, for example 192.168.1.10.'
    }
    $Ip = $parsedIp.ToString()
    $builder = [UriBuilder]::new($Protocol, $Ip)
    if ($PSBoundParameters.ContainsKey('Port')) { $builder.Port = $Port }
    $CalendarBaseUrl = $builder.Uri.GetLeftPart([UriPartial]::Authority)
} elseif ($PSBoundParameters.ContainsKey('Protocol') -or $PSBoundParameters.ContainsKey('Port')) {
    throw 'Use -Protocol and -Port together with -Ip.'
}
$CalendarEndpoint = '/rest/welcome/calendarEvents/ru'
$CalendarNotePrefixes = @('QA_NET')
if ($Window) {
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    if (-not $Ip -and -not (Test-CalendarAvailability ([uri]::new([uri]$CalendarBaseUrl, $CalendarEndpoint)))) {
        $Ip = '192.168.114.117'
        $Protocol = 'http'
        $CalendarBaseUrl = "http://$Ip"
        $WindowLogin = ''
        $WindowPassword = $null
        Write-Warning "Primary server unavailable. Checking $CalendarBaseUrl."
    }
    if ($Ip -and -not (Test-CalendarAvailability ([uri]::new([uri]$CalendarBaseUrl, $CalendarEndpoint)))) {
        throw "Calendar server unavailable at $CalendarBaseUrl."
    }
    if ($Protocol -eq 'http') {
        Write-Warning "HTTP does not encrypt your local login, password or session. Server: $CalendarBaseUrl"
        if ((Read-Host 'Type HTTP to continue or press Enter to cancel') -cne 'HTTP') { return }
    }
    Write-Host "Calendar: $CalendarBaseUrl"
}



function Clear-CalendarText([string]$Text) {
    $Text = $Text.Replace([char]0xA0, ' ').Replace("`r`n", "`n").Replace("`r", "`n")
    $Text = $Text -replace '[ \t]+\n', "`n" -replace '\n{3,}', "`n`n" -replace '[ \t]{2,}', ' '
    return $Text.Trim()
}

function Get-CalendarResponseText($Response) {
    # Windows PowerShell 5.1 can decode JSON without charset using the wrong encoding.
    # The API's JSON bytes are UTF-8. Prefer the original bytes over Content.
    if ($null -ne $Response.RawContentStream) {
        $stream = $Response.RawContentStream
        $position = if ($stream.CanSeek) { $stream.Position } else { 0 }
        $copy = New-Object IO.MemoryStream
        try {
            if ($stream.CanSeek) { $stream.Position = 0 }
            $stream.CopyTo($copy)
            return ([Text.UTF8Encoding]::new($false, $true).GetString($copy.ToArray())).TrimStart([char]0xFEFF)
        } finally {
            $copy.Dispose()
            if ($stream.CanSeek) { $stream.Position = $position }
        }
    }
    return ([string]$Response.Content).TrimStart([char]0xFEFF)
}

function ConvertFrom-CalendarHtml([string]$Text) {
    # Strip markup without executing scripts or loading external HTML resources.
    $Text = $Text -replace '(?is)<(script|style)\b[^>]*>.*?</\1\s*>', ''
    $Text = $Text -replace '(?i)<br\s*/?>|</(?:p|div)\s*>', "`n"
    $Text = $Text -replace '(?s)<[^>]*>', ''
    return Clear-CalendarText ([System.Net.WebUtility]::HtmlDecode($Text))
}

function Remove-QuestionNumber([string]$Text) {
    return ($Text -replace '^\s*(?:вопрос\s*)?№?\s*\d+\s*[.)-]?\s*', '').Trim()
}

function ConvertFrom-CalendarEvents {
    param([object[]]$Events, [string[]]$Prefixes = @('QA_NET'))
    $pairs = [ordered]@{}
    foreach ($event in $Events) {
        if ($event.type -cne 'personal' -or -not $event.description) { continue }
        $allowed = $Prefixes.Count -eq 0
        foreach ($prefix in $Prefixes) {
            if (([string]$event.title).StartsWith($prefix, [StringComparison]::Ordinal)) { $allowed = $true; break }
        }
        if (-not $allowed) { continue }
        $raw = [string]$event.description
        # Rich text editors can store the custom question/answer tags as HTML entities.
        if ($raw -match '(?i)&lt;question&gt;') { $raw = [Net.WebUtility]::HtmlDecode($raw) }
        foreach ($match in [regex]::Matches($raw, '(?is)<question>\s*(.*?)\s*</question>\s*<answer>\s*(.*?)\s*</answer>')) {
            $q = Remove-QuestionNumber (ConvertFrom-CalendarHtml $match.Groups[1].Value)
            $a = Clear-CalendarText ((ConvertFrom-CalendarHtml $match.Groups[2].Value) -replace '^\s*(?:ответ|answer)\s*:\s*', '')
            if ($q -and $a) { $pairs[$q] = $a }
        }
        foreach ($block in ((ConvertFrom-CalendarHtml $raw) -split '\n{2,}')) {
            $b = Clear-CalendarText $block
            $marker = [regex]::Match($b, '(?i)\n\s*(?:ответ|answer)\s*:')
            if (-not $marker.Success) { continue }
            $q = Remove-QuestionNumber $b.Substring(0, $marker.Index)
            $a = Clear-CalendarText ($b.Substring($marker.Index) -replace '^\n\s*(?:ответ|answer)\s*:\s*', '')
            if ($q -and $a -and -not $pairs.Contains($q)) { $pairs[$q] = $a }
        }
    }
    foreach ($key in $pairs.Keys) { [pscustomobject]@{ question = $key; answer = $pairs[$key] } }
}

function Read-CalendarSecret([string]$Name) {
    $secret = Read-Host "Enter $Name (hidden input)" -AsSecureString
    $pointer = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secret)
    try { return [Runtime.InteropServices.Marshal]::PtrToStringBSTR($pointer) }
    finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($pointer); $secret.Dispose() }
}

function Update-CalendarDatabase {
    param([switch]$InMemory, [switch]$Reauthenticate)
    if ($CalendarBaseUrl -eq 'https://CHANGE-ME.example') { throw 'Set $CalendarBaseUrl in calendar.ps1 to your website origin first.' }
    $origin = [uri]$CalendarBaseUrl
    if (-not $origin.IsAbsoluteUri -or $origin.Scheme -notin @('http', 'https') -or $origin.UserInfo -or $origin.AbsolutePath -ne '/' -or $origin.Query -or $origin.Fragment) {
        throw 'CalendarBaseUrl must be an HTTP or HTTPS origin, for example https://university.example.'
    }
    $uri = [uri]::new($origin, $CalendarEndpoint)
    $headers = @{ Accept = 'application/json'; 'Content-Type' = 'application/json' }
    try {
        $auth = Get-CalendarAuthentication
        foreach ($name in $auth.Headers.Keys) { $headers[$name] = $auth.Headers[$name] }
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
        try {
            $response = Invoke-WebRequest -Uri $uri -Method Get -Headers $headers -WebSession $auth.Session -UseBasicParsing -TimeoutSec 30 -MaximumRedirection 0 -ErrorAction Stop
        } catch {
            # Do not echo request headers or authentication values in diagnostics.
            $status = if ($_.Exception.Response) { [int]$_.Exception.Response.StatusCode } else { 'unavailable' }
            if ($Reauthenticate -and $status -in @(401, 403)) {
                Write-Host 'Session expired or rejected. Please sign in again.'
                $null = Connect-Calendar
                # Only one retry; rejected credentials or permissions must not cause a loop.
                return Update-CalendarDatabase -InMemory:$InMemory
            }
            throw "Calendar request failed (HTTP $status). Check server availability and account permissions."
        }
        $content = Get-CalendarResponseText $response
        if (-not $content.TrimStart().StartsWith('[')) { throw 'Expected a JSON array of calendar events. Existing database was kept.' }
        $events = $content | ConvertFrom-Json -ErrorAction Stop
        $rows = @(ConvertFrom-CalendarEvents -Events $events -Prefixes $CalendarNotePrefixes)
        if ($rows.Count -eq 0) {
            $personal = @($events | Where-Object { $_.type -ceq 'personal' -and $_.description })
            $matching = @($personal | Where-Object {
                $title = [string]$_.title
                $selected = $CalendarNotePrefixes.Count -eq 0
                foreach ($prefix in $CalendarNotePrefixes) {
                    if ($title.StartsWith($prefix, [StringComparison]::Ordinal)) { $selected = $true; break }
                }
                $selected
            })
            throw "No question/answer pairs. Events: $(@($events).Count); personal notes with text: $($personal.Count); matching prefixes [$($CalendarNotePrefixes -join ', ')]: $($matching.Count). Check note titles and question/answer format."
        }
        Save-CalendarSession $auth.Session $auth.Headers
        return $rows
    } finally { $headers.Clear() }
}


# Passwords are never persisted. SecureString uses Windows current-user DPAPI.
$CalendarSessionPath = Join-Path $PSScriptRoot 'calendar-session.xml'
if ($Ip) {
    # Keep the domain session and each IP/protocol/port session separate.
    $sessionKey = ([uri]$CalendarBaseUrl).Authority -replace '[^a-zA-Z0-9.-]', '_'
    $CalendarSessionPath = Join-Path $PSScriptRoot ("calendar-session-{0}-{1}.xml" -f $Protocol, $sessionKey)
}
$CalendarLoginEndpoint = '/rest/api/login'

function Get-CalendarOrigin {
    $origin = [uri]$CalendarBaseUrl
    if (-not $origin.IsAbsoluteUri -or $origin.Scheme -notin @('http', 'https') -or $origin.UserInfo -or $origin.AbsolutePath -ne '/' -or $origin.Query -or $origin.Fragment) { throw 'CalendarBaseUrl must be an HTTP or HTTPS origin.' }
    return $origin
}

function Save-CalendarSession($Session, $Headers) {
    $origin = Get-CalendarOrigin
    $cookies = [ordered]@{}
    foreach ($path in @('/', $CalendarLoginEndpoint, $CalendarEndpoint)) {
        foreach ($cookie in $Session.Cookies.GetCookies([uri]::new($origin, $path))) {
            $cookies[($cookie.Domain + '|' + $cookie.Path + '|' + $cookie.Name)] = @{
                name = $cookie.Name; value = $cookie.Value; domain = $cookie.Domain; path = $cookie.Path
                secure = $cookie.Secure; httpOnly = $cookie.HttpOnly; expires = $cookie.Expires.ToString('o')
            }
        }
    }
    $json = @{ origin = $origin.AbsoluteUri; cookies = @($cookies.Values); headers = $Headers } | ConvertTo-Json -Depth 8 -Compress
    $secret = ConvertTo-SecureString $json -AsPlainText -Force
    try { $secret | Export-Clixml -LiteralPath $CalendarSessionPath -Force }
    finally { $secret.Dispose(); $json = $null }
}

function Read-CalendarSession {
    if (-not (Test-Path -LiteralPath $CalendarSessionPath)) { return $null }
    $secret = Import-Clixml -LiteralPath $CalendarSessionPath
    $pointer = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secret)
    try { $saved = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($pointer) | ConvertFrom-Json }
    finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($pointer); $secret.Dispose() }
    if ($saved.origin -ne (Get-CalendarOrigin).AbsoluteUri) { throw 'Session belongs to another website. Run calendar-listener.ps1 -Login.' }
    $session = New-Object Microsoft.PowerShell.Commands.WebRequestSession
    foreach ($row in $saved.cookies) {
        $cookie = New-Object Net.Cookie($row.name, $row.value, $row.path, $row.domain)
        $cookie.Secure = $row.secure; $cookie.HttpOnly = $row.httpOnly
        $cookie.Expires = [datetime]::Parse($row.expires, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind)
        if (-not $cookie.Expired) { $session.Cookies.Add($cookie) }
    }
    $headers = @{}
    foreach ($property in $saved.headers.PSObject.Properties) { $headers[$property.Name] = [string]$property.Value }
    return @{ Session = $session; Headers = $headers }
}

function Connect-Calendar {
    $origin = Get-CalendarOrigin
    $hasScriptCreds = -not [string]::IsNullOrWhiteSpace($PlatLogin) -and -not [string]::IsNullOrEmpty($PlatPassword)
    $preset = $Window -and -not [string]::IsNullOrWhiteSpace($WindowLogin) -and $WindowPassword.Length -gt 0
    if ($hasScriptCreds) {
        $login = $PlatLogin
        $password = $PlatPassword
    } elseif ($preset) {
        $login = $WindowLogin
        $password = [PSCredential]::new($login, $WindowPassword).GetNetworkCredential().Password
    } else {
        $login = Read-Host 'Login'
        $password = Read-CalendarSecret 'password'
    }
    if (-not $login) { throw 'Login must not be empty.' }
    if (-not $password) { throw 'Password must not be empty.' }
    $session = New-Object Microsoft.PowerShell.Commands.WebRequestSession
    $body = @{ authForDeductedStudentsAndGraduates = 'false'; icNumber = $null; iin = $null; login = $login; password = $password } | ConvertTo-Json -Compress
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    try {
        try {
            $response = Invoke-WebRequest -Uri ([uri]::new($origin, $CalendarLoginEndpoint)) -Method Post -WebSession $session -Headers @{ Accept = 'application/json' } -ContentType 'application/json; charset=utf-8' -Body ([Text.Encoding]::UTF8.GetBytes($body)) -UseBasicParsing -TimeoutSec 30 -MaximumRedirection 0 -ErrorAction Stop
        } catch {
            $status = if ($_.Exception.Response) { [int]$_.Exception.Response.StatusCode } else { 'unavailable' }
            throw "Login request failed (HTTP $status). Session was not replaced."
        }
    } finally { $password = $null; $body = $null }
    $result = $null
    if (([string]$response.Content).TrimStart().StartsWith('{')) {
        $result = $response.Content | ConvertFrom-Json -ErrorAction Stop
        if ($result.success -eq $false -or $result.authenticated -eq $false) { throw 'Login rejected. Session was not replaced.' }
    }
    $headers = @{}
    foreach ($container in @($result, $result.data)) {
        if ($null -eq $container) { continue }
        foreach ($name in @('sid', 'token')) {
            if ($container.$name -is [string] -and $container.$name) { $headers[$name] = $container.$name }
        }
        if ($container.auth_token -is [string] -and $container.auth_token) { $headers.token = $container.auth_token }
    }
    $cookies = $session.Cookies.GetCookies([uri]::new($origin, $CalendarEndpoint))
    # The login JSON auth_token is the API token; plt_auth_cookie is NOT that token.
    if (-not $headers.sid -and $cookies['plt_sid']) { $headers.sid = $cookies['plt_sid'].Value }
    if (-not $headers.token -or -not $headers.sid) { throw 'Login response has no API token or sid. Session was not replaced.' }
    Save-CalendarSession $session $headers
    Write-Host 'Session saved for this Windows user. Password was not saved.'
    return @{ Session = $session; Headers = $headers }
}

function Get-CalendarAuthentication {
    if (-not [string]::IsNullOrWhiteSpace($PlatLogin) -and -not [string]::IsNullOrEmpty($PlatPassword)) {
        return Connect-Calendar
    }
    if ($Window -and -not [string]::IsNullOrWhiteSpace($WindowLogin) -and $WindowPassword.Length -gt 0) {
        return Connect-Calendar
    }
    $auth = Read-CalendarSession
    if ($null -eq $auth) { $auth = Connect-Calendar }
    return $auth
}

function Start-EmbeddedListener {
    param([object[]]$Entries, [switch]$Check)
    $rows = @($Entries)
    if ($rows.Count -eq 0) { throw 'No question/answer pairs supplied.' }
Add-Type -AssemblyName System.Windows.Forms
Add-Type -ReferencedAssemblies System.Windows.Forms -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;
using System.Windows.Forms;

public static class RussianWordListener
{
    public static bool StoppedByHotkey { get; private set; }
    private delegate IntPtr HookProc(int code, IntPtr message, IntPtr data);
    private static readonly HookProc Callback = OnKey;
    private static IntPtr hook;
    private static readonly HashSet<int> pressed = new HashSet<int>();
    private static readonly HashSet<int> swallowed = new HashSet<int>();
    private static readonly StringBuilder buffer = new StringBuilder();
    private static readonly Queue<char> pending = new Queue<char>();
    private static Dictionary<string, string> answers;
    private static string answer = "";
    private static int position;
    private static bool ctrlLeft, ctrlRight, altLeft, altRight, shiftLeft, shiftRight;
    private static Timer timer;

    public static string NormalizeQuery(string text) {
        return System.Text.RegularExpressions.Regex.Replace(text ?? "", @"\s+", " ").Trim();
    }
    public static string FindAnswer(Dictionary<string, string> dictionary, string query) {
        query = NormalizeQuery(query);
        if (query.Length == 0) return "";
        // Return the first question containing the query, without exact-match priority.
        foreach (KeyValuePair<string, string> pair in dictionary) {
            if (pair.Key.IndexOf(query, StringComparison.OrdinalIgnoreCase) >= 0) return pair.Value;
        }
        return "";
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct KeyData { public uint vk, scan, flags, time; public UIntPtr extra; }
    [StructLayout(LayoutKind.Sequential)]
    private struct KeyboardInput { public ushort vk, scan; public uint flags, time; public UIntPtr extra; }
    [StructLayout(LayoutKind.Sequential)]
    private struct MouseInput { public int x, y; public uint data, flags, time; public UIntPtr extra; }
    [StructLayout(LayoutKind.Explicit)]
    private struct InputUnion {
        [FieldOffset(0)] public KeyboardInput keyboard;
        [FieldOffset(0)] public MouseInput mouse;
    }
    [StructLayout(LayoutKind.Sequential)]
    private struct Input { public uint type; public InputUnion value; }

    [DllImport("user32.dll", SetLastError=true)] private static extern IntPtr SetWindowsHookEx(int id, HookProc proc, IntPtr module, uint thread);
    [DllImport("user32.dll")] private static extern bool UnhookWindowsHookEx(IntPtr handle);
    [DllImport("user32.dll")] private static extern IntPtr CallNextHookEx(IntPtr handle, int code, IntPtr message, IntPtr data);
    [DllImport("kernel32.dll", CharSet=CharSet.Unicode)] private static extern IntPtr GetModuleHandle(string name);
    [DllImport("user32.dll")] private static extern short GetAsyncKeyState(int key);
    [DllImport("user32.dll")] private static extern short GetKeyState(int key);
    [DllImport("user32.dll")] private static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] private static extern uint GetWindowThreadProcessId(IntPtr window, IntPtr process);
    [DllImport("user32.dll")] private static extern IntPtr GetKeyboardLayout(uint thread);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] private static extern int ToUnicodeEx(uint vk, uint scan, byte[] state, StringBuilder text, int size, uint flags, IntPtr layout);
    [DllImport("user32.dll", SetLastError=true)] private static extern uint SendInput(uint count, Input[] inputs, int size);

    private static bool Down(int key) { return (GetAsyncKeyState(key) & 0x8000) != 0; }
    private static bool Modifier(int key) {
        return key == 16 || key == 17 || key == 18 || (key >= 160 && key <= 165) || key == 91 || key == 92;
    }
    private static Input MakeInput(ushort vk, ushort scan, uint flags) {
        Input i = new Input(); i.type = 1;
        i.value.keyboard.vk = vk; i.value.keyboard.scan = scan; i.value.keyboard.flags = flags;
        return i;
    }
    private static void Emit(char ch) {
        // Temporarily release modifiers so Unicode input is not interpreted as Ctrl+key.
        List<Input> inputs = new List<Input>();
        List<int> modifiers = new List<int>();
        foreach (int key in new int[] {160,161,162,163,164,165,91,92}) {
            if (Down(key)) { modifiers.Add(key); inputs.Add(MakeInput((ushort)key, 0, (uint)(2 | ((key == 163 || key == 165 || key == 91 || key == 92) ? 1 : 0)))); }
        }
        inputs.Add(MakeInput(0, ch, 4));
        inputs.Add(MakeInput(0, ch, 6));
        foreach (int key in modifiers) inputs.Add(MakeInput((ushort)key, 0, (uint)((key == 163 || key == 165 || key == 91 || key == 92) ? 1 : 0)));
        Input[] batch = inputs.ToArray();
        if (SendInput((uint)batch.Length, batch, Marshal.SizeOf(typeof(Input))) != batch.Length) {
            answer = ""; pending.Clear();
            System.Media.SystemSounds.Beep.Play();
        }
    }
    private static IntPtr OnKey(int code, IntPtr message, IntPtr data) {
        if (code < 0) return CallNextHookEx(hook, code, message, data);
        KeyData e = (KeyData)Marshal.PtrToStructure(data, typeof(KeyData));
        // Never collect or react to synthesized keystrokes, including our own output.
        if ((e.flags & 0x10) != 0) return CallNextHookEx(hook, code, message, data);
        int vk = (int)e.vk;
        bool down = message.ToInt64() == 0x100 || message.ToInt64() == 0x104;
        bool up = message.ToInt64() == 0x101 || message.ToInt64() == 0x105;
        if (!down && !up) return CallNextHookEx(hook, code, message, data);
        if (vk == 162 || vk == 17) ctrlLeft = down;
        if (vk == 163) ctrlRight = down;
        if (vk == 164 || vk == 18) altLeft = down;
        if (vk == 165) altRight = down;
        if (vk == 160 || vk == 16) shiftLeft = down;
        if (vk == 161) shiftRight = down;
        if (up) {
            pressed.Remove(vk);
            if (swallowed.Remove(vk)) return new IntPtr(1);
            return CallNextHookEx(hook, code, message, data);
        }
        bool first = pressed.Add(vk);
        if (swallowed.Contains(vk)) return new IntPtr(1);
        bool ctrl = ctrlLeft || ctrlRight;
        bool alt = altLeft || altRight;
        if (ctrl && alt && vk == 123) {
            StoppedByHotkey = true; swallowed.Add(vk); Application.ExitThread(); return new IntPtr(1);
        }
        if ((ctrl && alt && (vk == 189 || vk == 109)) || (!ctrl && !alt && (shiftLeft || shiftRight) && vk == 189)) {
            if (first) {
                answer = FindAnswer(answers, buffer.ToString());
                position = 0; buffer.Clear(); pending.Clear();
            }
            swallowed.Add(vk); return new IntPtr(1);
        }
        if (ctrl && position < answer.Length && !Modifier(vk)) {
            if (first) pending.Enqueue(answer[position++]);
            swallowed.Add(vk); return new IntPtr(1);
        }
        if (!ctrl && !alt && !Down(91) && !Down(92)) {
            if (vk == 8) { if (buffer.Length > 0) buffer.Length--; }
            else {
                byte[] state = new byte[256];
                if (Down(16)) state[16] = 0x80;
                state[20] = (byte)(GetKeyState(20) & 1);
                IntPtr layout = GetKeyboardLayout(GetWindowThreadProcessId(GetForegroundWindow(), IntPtr.Zero));
                StringBuilder text = new StringBuilder(8);
                int count = ToUnicodeEx(e.vk, e.scan, state, text, text.Capacity, 4, layout);
                for (int n = 0; n < count && n < text.Length; n++) {
                    char ch = Char.ToLowerInvariant(text[n]);
                    if (!Char.IsControl(ch)) {
                        if (buffer.Length >= 2048) buffer.Clear();
                        buffer.Append(ch);
                    }
                }
            }
        }
        return CallNextHookEx(hook, code, message, data);
    }
    public static void Run(Dictionary<string, string> dictionary) {
        StoppedByHotkey = false;
        answers = dictionary;
        ctrlLeft = Down(162); ctrlRight = Down(163); altLeft = Down(164); altRight = Down(165); shiftLeft = Down(160); shiftRight = Down(161);
        hook = SetWindowsHookEx(13, Callback, GetModuleHandle(null), 0);
        if (hook == IntPtr.Zero) throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error());
        timer = new Timer(); timer.Interval = 15;
        timer.Tick += delegate { if (pending.Count > 0) Emit(pending.Dequeue()); };
        try { timer.Start(); Application.Run(); }
        finally { timer.Dispose(); UnhookWindowsHookEx(hook); buffer.Clear(); pending.Clear(); answer = ""; }
    }
}
'@

$dictionary = New-Object 'System.Collections.Generic.Dictionary[string,string]' ([StringComparer]::OrdinalIgnoreCase)
foreach ($row in $rows) {
    $key = [RussianWordListener]::NormalizeQuery([string]$row.question)
    if (-not $key -or -not $row.answer) { throw 'Database contains an empty question or answer.' }
    $dictionary[$key] = [string]$row.answer
}
if ($Check) { Write-Host 'OK: C# compiled and dictionary validated. Keyboard hook was not started.'; return }

$created = $false
$mutex = New-Object System.Threading.Mutex($true, 'Local\RussianWordListener_v1', [ref]$created)
if (-not $created) { $mutex.Dispose(); return }
try {
    [RussianWordListener]::Run($dictionary)
    $script:DeleteFilesAfterStop = [RussianWordListener]::StoppedByHotkey
}
finally { $dictionary.Clear(); $rows = $null; $Entries = $null; $mutex.ReleaseMutex(); $mutex.Dispose() }

}

function Remove-CalendarRunFiles {
    param([string]$SessionPath, [string]$ScriptPath)
    foreach ($file in @($SessionPath, $ScriptPath)) {
        try {
            if (Test-Path -LiteralPath $file -PathType Leaf) {
                Remove-Item -LiteralPath $file -Force -ErrorAction Stop
            }
        } catch {
            Write-Warning ("Could not delete {0}: {1}" -f $file, $_.Exception.Message)
        }
    }
}

function Show-CalendarSearch([object[]]$Pairs, [string]$Address) {
    Add-Type -AssemblyName System.Windows.Forms
    $form = New-Object Windows.Forms.Form
    try {
        $form.Text = "Поиск по календарю — $Address"
        $form.Width = 740
        $form.Height = 480
        $form.StartPosition = 'CenterScreen'
        $query = New-Object Windows.Forms.TextBox
        $query.Dock = 'Top'
        $button = New-Object Windows.Forms.Button
        $button.Dock = 'Top'
        $button.Height = 36
        $button.Text = 'Найти  (Enter, F3, Shift + F2 или Ctrl + Alt + минус)'
        $output = New-Object Windows.Forms.TextBox
        $output.Multiline = $true
        $output.ReadOnly = $true
        $output.ScrollBars = 'Vertical'
        $output.Dock = 'Fill'
        $output.Text = 'Введите часть вопроса в верхнее поле.'
        $form.Controls.AddRange(@($output, $button, $query))
        $form.AcceptButton = $button
        $form.KeyPreview = $true
        $button.Add_Click({
            $term = ($query.Text -replace '\s+', ' ').Trim()
            $output.Text = 'Введите часть вопроса.'
            if ($term) {
                $output.Text = 'Совпадений нет.'
                foreach ($pair in $Pairs) {
                    $question = [string]$pair.question -replace '\s+', ' '
                    if ($question.IndexOf($term, [StringComparison]::OrdinalIgnoreCase) -ge 0) {
                        $output.Text = $question + [Environment]::NewLine + [Environment]::NewLine + $pair.answer
                        break
                    }
                }
            }
            $query.SelectAll()
            $null = $query.Focus()
        })
        $form.Add_KeyDown({
            param($sender, $key)
            if ($key.KeyCode -in @([Windows.Forms.Keys]::F3, [Windows.Forms.Keys]::Enter) -or
                ($key.Shift -and -not $key.Control -and -not $key.Alt -and $key.KeyCode -in @([Windows.Forms.Keys]::F2, [Windows.Forms.Keys]::OemMinus)) -or
                ($key.Control -and $key.Alt -and $key.KeyCode -in @([Windows.Forms.Keys]::OemMinus, [Windows.Forms.Keys]::Subtract))) {
                $key.SuppressKeyPress = $true
                $button.PerformClick()
            }
        })
        $form.ActiveControl = $query
        $null = $form.ShowDialog()
    } finally { $form.Dispose() }
}

if ($Window) {
    try {
        $pairs = @(Update-CalendarDatabase -InMemory -Reauthenticate)
        $WindowPassword = $null
        Show-CalendarSearch -Pairs $pairs -Address $CalendarBaseUrl
    } finally { $pairs = $null; $WindowPassword = $null }
    return
}

if ($SelfTest) {
    $sample = [pscustomobject]@{
        type = 'personal'; title = 'QA_NET test'
        description = '<question>Дербес компьютер, компьютердің құрылғылары</question><answer>Қазақша жауап</answer>'
    }
    $parsed = @(ConvertFrom-CalendarEvents -Events @($sample))
    if ($parsed.Count -ne 1 -or $parsed[0].answer -cne 'Қазақша жауап') { throw 'Standalone parser test failed.' }
    Start-EmbeddedListener -Entries $parsed -Check
    $test = New-Object 'System.Collections.Generic.Dictionary[string,string]' ([StringComparer]::OrdinalIgnoreCase)
    $test.Add($parsed[0].question, $parsed[0].answer)
    $test.Add('Дербес', 'later exact match')
    if ([RussianWordListener]::FindAnswer($test, 'дербес') -cne 'Қазақша жауап') { throw 'Standalone partial search failed.' }
    Write-Host 'PASS: standalone compilation, Unicode parser and first partial match. No network or keyboard hook used.'
    return
}
if ($Login) { $null = Connect-Calendar; return }
if (-not $Worker -and -not $Check) {
    # Verify actual API access while prompts are still visible, not just session-file existence.
    $null = Update-CalendarDatabase -InMemory -Reauthenticate
    $hostExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $arguments = '-NoProfile -STA -ExecutionPolicy Bypass -File "{0}" -Worker' -f $PSCommandPath
    if ($Ip) {
        $arguments += ' -Ip "{0}" -Protocol {1}' -f $Ip, $Protocol
        if ($PSBoundParameters.ContainsKey('Port')) { $arguments += ' -Port {0}' -f $Port }
    }
    $process = Start-Process -FilePath $hostExe -ArgumentList $arguments -WindowStyle Hidden -PassThru
    Write-Host "Started calendar/listener process: PID $($process.Id). Stop: Ctrl+Alt+F12."
    return
}

$entries = $null
$owner = $null
$ownsMutex = $false
$script:DeleteFilesAfterStop = $false
try {
    if ($Worker) {
        # Prevent multiple launchers from downloading and starting listeners concurrently.
        $owner = New-Object Threading.Mutex($true, 'Local\CalendarListenerLauncher_v1', [ref]$ownsMutex)
        if (-not $ownsMutex) { return }
        $existing = $null
        if ([Threading.Mutex]::TryOpenExisting('Local\RussianWordListener_v1', [ref]$existing)) {
            $existing.Dispose()
            throw 'A listener is already running. Stop it with Ctrl+Alt+F12 before starting this script.'
        }
        if ($null -eq (Read-CalendarSession)) { throw 'No saved session. Run calendar-listener.ps1 in a visible PowerShell window first.' }
    }
    $entries = @(Update-CalendarDatabase -InMemory -Reauthenticate:$Check)
    Write-Host "Loaded $($entries.Count) pairs into memory. No JSON file written."
    if ($Check) {
        Start-EmbeddedListener -Check -Entries $entries
    } else {
        # Run synchronously: this process owns the data and the keyboard hook.
        Start-EmbeddedListener -Entries $entries
    }
} catch {
    if ($Worker) {
        Add-Type -AssemblyName System.Windows.Forms
        $null = [Windows.Forms.MessageBox]::Show($_.Exception.Message, 'Calendar listener: startup failed')
    } else { throw }
} finally {
    $entries = $null
    if ($ownsMutex) { $owner.ReleaseMutex() }
    if ($null -ne $owner) { $owner.Dispose() }
    if ($script:DeleteFilesAfterStop) {
        Remove-CalendarRunFiles -SessionPath $CalendarSessionPath -ScriptPath $PSCommandPath
    }
}