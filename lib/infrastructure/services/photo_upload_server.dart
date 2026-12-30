import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'calendar_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart';
import 'package:logging/logging.dart';

/// What the frame knows about a phone that is sending photos right now.
class UploadStatus {
  /// idle, connected (page opened), receiving, finishing
  final String phase;
  final int expected; // photos the phone said it will send (0 = unknown)
  final int done; // photos fully received in this batch
  final double fraction; // progress of the photo being received, 0..1
  const UploadStatus(this.phase, {this.expected = 0, this.done = 0, this.fraction = 0});
}

/// A tiny web page served by the frame itself so that anyone on the same
/// Wi-Fi can send photos from a phone browser. No app and no account needed.
/// It only accepts image uploads; it cannot list, show or delete anything.
class PhotoUploadServer {
  PhotoUploadServer._();
  static final PhotoUploadServer instance = PhotoUploadServer._();

  static const int port = 8080;
  static const String targetDir = '/storage/emulated/0/Pictures/Frame';
  static const int _maxBytes = 60 * 1024 * 1024;
  static const _allowed = ['jpg', 'jpeg', 'png', 'webp', 'heic', 'heif', 'gif'];

  final _log = Logger('PhotoUploadServer');
  HttpServer? _server;

  /// Number of photos received since the app started.
  final ValueNotifier<int> received = ValueNotifier<int>(0);

  /// Live status for on-screen reassurance while a phone is sending.
  final ValueNotifier<UploadStatus> status = ValueNotifier<UploadStatus>(const UploadStatus('idle'));

  /// Called when the phone says it has sent everything.
  VoidCallback? onBatchEnd;

  int _expected = 0;
  int _batchDone = 0;
  DateTime _lastNotify = DateTime.fromMillisecondsSinceEpoch(0);
  Timer? _idleTimer;

  void _set(String phase, {double fraction = 0}) {
    status.value = UploadStatus(phase, expected: _expected, done: _batchDone, fraction: fraction);
    _idleTimer?.cancel();
    // Never leave a stale message on screen if the phone goes away.
    _idleTimer = Timer(Duration(seconds: phase == 'connected' ? 120 : 45), resetStatus);
  }

  void resetStatus() {
    _idleTimer?.cancel();
    _expected = 0;
    _batchDone = 0;
    status.value = const UploadStatus('idle');
  }

  /// Full path of the photo saved most recently.
  String? lastSavedPath;

  /// Called after each saved photo (used to refresh the photo list).
  VoidCallback? onPhotoSaved;

  Future<void> start() async {
    if (_server != null) return;
    try {
      _server = await HttpServer.bind(InternetAddress.anyIPv4, port, shared: true);
      _server!.listen(_handle, onError: (e) => _log.warning('Server error', e));
      _log.info('Upload page listening on port $port');
    } catch (e) {
      _log.warning('Could not start upload page', e);
      _server = null;
    }
  }

  /// The address to show in the QR code, or null when there is no Wi-Fi.
  Future<String?> address() async {
    try {
      final list = await NetworkInterface.list(type: InternetAddressType.IPv4, includeLoopback: false);
      NetworkInterface? pick;
      for (final n in list) {
        if (n.name.startsWith('wlan')) pick = n;
      }
      pick ??= list.isNotEmpty ? list.first : null;
      if (pick == null || pick.addresses.isEmpty) return null;
      return 'http://${pick.addresses.first.address}:$port';
    } catch (_) {
      return null;
    }
  }

  Future<void> _handle(HttpRequest req) async {
    try {
      if (req.method == 'GET' && (req.uri.path == '/' || req.uri.path == '/index.html')) {
        req.response.headers.contentType = ContentType.html;
        req.response.headers.set('Cache-Control', 'no-store');
        if (status.value.phase == 'idle') _set('connected');
        req.response.write(_page);
        await req.response.close();
        return;
      }
      if (req.method == 'GET' && req.uri.path == '/calendar') {
        final n = CalendarService.instance.linkCount;
        req.response.headers.contentType = ContentType.html;
        req.response.headers.set('Cache-Control', 'no-store');
        req.response.write(_calendarPage.replaceFirst(
            '__STATE__', n == 0 ? (CalendarService.instance.off ? 'No calendar is showing.' : 'A sample calendar is showing until you add yours.') : (n == 1 ? 'One calendar is connected.' : '$n calendars are connected.')));
        await req.response.close();
        return;
      }
      if (req.method == 'POST' && req.uri.path == '/calendar') {
        final body = await utf8.decoder.bind(req).join();
        final err = await CalendarService.instance.setLinks(body.length > 8000 ? '' : body);
        req.response.headers.contentType = ContentType('text', 'plain', charset: 'utf-8');
        req.response.write(err ?? (CalendarService.instance.linkCount > 0 ? 'Done. The calendar is now on the frame.' : (CalendarService.instance.off ? 'Calendar removed.' : 'Done. The sample calendar is showing.')));
        await req.response.close();
        return;
      }
      if (req.method == 'POST' && req.uri.path == '/begin') {
        _expected = int.tryParse(req.uri.queryParameters['n'] ?? '') ?? 0;
        _batchDone = 0;
        _set('receiving');
        req.response.write('ok');
        await req.response.close();
        return;
      }
      if (req.method == 'POST' && req.uri.path == '/end') {
        if (_batchDone > 0) {
          _set('finishing');
          onBatchEnd?.call();
        } else {
          resetStatus();
        }
        req.response.write('ok');
        await req.response.close();
        return;
      }
      if (req.method == 'POST' && req.uri.path == '/upload') {
        await _upload(req);
        return;
      }
      req.response.statusCode = HttpStatus.notFound;
      await req.response.close();
    } catch (e) {
      _log.warning('Request failed', e);
      try {
        req.response.statusCode = HttpStatus.internalServerError;
        await req.response.close();
      } catch (_) {}
    }
  }

  Future<void> _upload(HttpRequest req) async {
    final raw = req.uri.queryParameters['name'] ?? 'photo.jpg';
    var base = raw.split('/').last.split('\\').last.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    final dot = base.lastIndexOf('.');
    var ext = dot > 0 ? base.substring(dot + 1).toLowerCase() : '';
    var stem = dot > 0 ? base.substring(0, dot) : base;
    if (!_allowed.contains(ext)) {
      req.response.statusCode = HttpStatus.unsupportedMediaType;
      req.response.write('Only photos can be sent.');
      await req.response.close();
      return;
    }
    if (stem.isEmpty) stem = 'photo';
    if (stem.length > 60) stem = stem.substring(0, 60);
    if (req.contentLength > _maxBytes) {
      req.response.statusCode = HttpStatus.requestEntityTooLarge;
      await req.response.close();
      return;
    }
    final dir = Directory('$targetDir/.incoming');
    if (!await dir.exists()) await dir.create(recursive: true);
    final stamp = DateTime.now().millisecondsSinceEpoch;
    // Received into a hidden folder so the slideshow never shows a half-made photo
    final file = File('${dir.path}/${stem}_$stamp.$ext');
    final sink = file.openWrite();
    var total = 0;
    var ok = true;
    try {
      await for (final chunk in req) {
        total += chunk.length;
        if (total > _maxBytes) {
          ok = false;
          break;
        }
        sink.add(chunk);
        final now = DateTime.now();
        if (now.difference(_lastNotify).inMilliseconds > 250) {
          _lastNotify = now;
          final len = req.contentLength;
          _set('receiving', fraction: len > 0 ? (total / len).clamp(0.0, 1.0) : 0);
        }
      }
    } catch (_) {
      ok = false;
    }
    await sink.flush();
    await sink.close();
    if (!ok || total == 0) {
      try {
        await file.delete();
      } catch (_) {}
      req.response.statusCode = HttpStatus.badRequest;
      await req.response.close();
      return;
    }
    _set('receiving', fraction: 1);
    final shown = await _finish(file, ext);
    lastSavedPath = shown;
    // A photo the frame already had comes back as the existing file: not counted as new
    final isNew = shown.contains('_$stamp');
    _set('receiving', fraction: 1);
    if (isNew) {
      _batchDone++;
      received.value = received.value + 1;
    }
    _log.info('Saved ${file.path} ($total bytes)');
    onPhotoSaved?.call();
    req.response.statusCode = HttpStatus.ok;
    req.response.write('ok');
    await req.response.close();
  }

  /// Enhances the photo for the panel (native side) and moves it into the
  /// slideshow folder. Falls back to the untouched photo on any problem.
  Future<String> _finish(File raw, String ext) async {
    if (ext != 'gif') {
      try {
        final shown = await const MethodChannel('frame/system')
            .invokeMethod<String>('enhance', {'path': raw.path, 'dir': targetDir})
            .timeout(const Duration(seconds: 60));
        if (shown != null) return shown;
      } catch (e) {
        _log.warning('Enhance unavailable, keeping original', e);
      }
    }
    final dest = '$targetDir/${raw.uri.pathSegments.last}';
    try {
      return (await raw.rename(dest)).path;
    } catch (_) {
      await raw.copy(dest);
      await raw.delete();
      return dest;
    }
  }

  static const String _calendarPage = r'''<!DOCTYPE html>
<html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Calendar on the frame</title>
<style>
body{margin:0;font-family:system-ui,-apple-system,sans-serif;background:#10141b;color:#f2f5fa;text-align:center;padding:28px 20px}
h1{font-size:26px;margin:18px 0 8px}
p{font-size:17px;line-height:1.45;color:#c3cbdb;margin:8px 0}
ol{text-align:left;max-width:420px;margin:16px auto;color:#c3cbdb;font-size:16px;line-height:1.55;padding-left:22px}
textarea{width:100%;max-width:420px;height:120px;font-size:16px;border-radius:12px;padding:12px;box-sizing:border-box;border:0;margin-top:8px}
button{display:block;width:100%;max-width:420px;margin:14px auto;background:#3b82f6;color:#fff;font-size:20px;font-weight:600;padding:18px;border-radius:16px;border:0}
button.g{background:transparent;color:#c3cbdb;font-size:17px;border:1px solid #4b5568}
#s{font-size:19px;min-height:52px;margin-top:14px}
a{color:#9cc4ff;font-size:17px}
</style></head><body>
<h1>Show a calendar on the frame</h1>
<p id="st">__STATE__</p>
<ol><li>On a computer, open Google Calendar and go to Settings.</li><li>Click the name of your calendar, then "Integrate calendar".</li><li>Copy the "Secret address in iCal format" and paste it below. For more than one calendar, paste one link per line.</li></ol>
<textarea id="t" placeholder="Paste the calendar link here" autocapitalize="off" autocorrect="off" spellcheck="false"></textarea>
<button id="b">Save</button>
<button id="r" class="g">Remove the calendar</button>
<button id="d" class="g">Show the sample calendar</button>
<div id="s"></div>
<p style="margin-top:26px"><a href="/">Add photos</a></p>
<script>
var t=document.getElementById('t'),s=document.getElementById('s');
function send(v){s.textContent='Checking...';fetch('/calendar',{method:'POST',body:v}).then(function(r){return r.text()}).then(function(x){s.textContent=x;if(x.indexOf('Done')==0||x.indexOf('Calendar removed')==0){t.value='';}}).catch(function(){s.textContent='Could not reach the frame. Check you are on the same Wi-Fi.'});}
document.getElementById('b').onclick=function(){if(!t.value.trim()){s.textContent='Paste a calendar link first.';return;}send(t.value);};
document.getElementById('r').onclick=function(){send('');};
document.getElementById('d').onclick=function(){send('sample');};
</script></body></html>''';

  static const String _page = '''<!DOCTYPE html>
<html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Add photos to the frame</title>
<style>
body{margin:0;font-family:system-ui,-apple-system,sans-serif;background:#10141b;color:#f2f5fa;text-align:center;padding:28px 20px}
h1{font-size:26px;margin:18px 0 8px}
p{font-size:17px;line-height:1.45;color:#c3cbdb;margin:8px 0}
label{display:block;background:#3b82f6;color:#fff;font-size:22px;font-weight:600;padding:22px;border-radius:16px;margin:26px auto;max-width:420px}
input{display:none}
#s{font-size:20px;color:#f2f5fa;min-height:60px;margin-top:18px}
.ok{color:#6ee7a0;font-size:24px;font-weight:600;margin-top:6px}.sm{font-size:16px;color:#c3cbdb;margin-top:8px}.bad{color:#ffb4a8;font-size:18px;margin-top:14px}.tick{width:84px;height:84px;line-height:84px;border-radius:50%;background:#1f9d55;color:#fff;font-size:52px;margin:6px auto}#bar{display:none;height:14px;background:#263042;border-radius:8px;max-width:420px;margin:26px auto;overflow:hidden}#fill{height:14px;width:0;background:#3b82f6;transition:width .3s}
</style></head><body>
<h1>Add photos to the frame</h1>
<p id="intro">Choose as many photos as you like.</p>
<label for="f" id="btn">Choose photos</label>
<input id="f" type="file" accept="image/*" multiple>
<div id="bar"><div id="fill"></div></div>
<div id="s"></div>
<p style="margin-top:34px"><a href="/calendar" style="color:#9cc4ff;font-size:17px">Show a calendar on the frame</a></p>
<script>
var f=document.getElementById('f'),s=document.getElementById('s'),btn=document.getElementById('btn'),bar=document.getElementById('bar'),fill=document.getElementById('fill');
f.onchange=async function(){
  var n=f.files.length,done=0,bad=0;
  if(!n)return;
  btn.style.display='none';bar.style.display='block';fill.style.width='3%';
  try{await fetch('/begin?n='+n,{method:'POST'});}catch(e){}
  for(var i=0;i<n;i++){
    s.innerHTML='Sending photo '+(i+1)+' of '+n+'<br><span class="sm">'+(n>1&&i==n-1?'Last one. ':'')+'Keep this page open. The frame shows the progress too.</span>';
    try{
      var r=await fetch('/upload?name='+encodeURIComponent(f.files[i].name||'photo.jpg'),{method:'POST',body:f.files[i]});
      if(r.ok)done++;else bad++;
    }catch(e){bad++;}
    fill.style.width=Math.round((i+1)*100/n)+'%';
  }
  s.innerHTML='Nearly there<br><span class="sm">The frame is adding your photos to the slideshow.</span>';
  try{await fetch('/end',{method:'POST'});}catch(e){}
  await new Promise(function(r){setTimeout(r,1500);});
  bar.style.display='none';
  var h='';
  if(done>0){h+='<div class="tick">&#10003;</div><div class="ok">Done. '+done+(done==1?' photo is':' photos are')+' on the frame.</div><div class="sm">Look at the frame: it is showing your newest photo now.</div>';}
  if(bad>0){h+='<div class="bad">'+bad+(bad==1?' photo':' photos')+' could not be sent. Check you are on the same Wi-Fi as the frame and try again.</div>';}
  s.innerHTML=h;
  btn.textContent='Send more photos';btn.style.display='block';
  f.value='';
};
</script></body></html>''';
}
