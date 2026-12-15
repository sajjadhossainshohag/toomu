import 'dart:convert';
import 'dart:isolate';

/// From this many characters on, JSON is decoded on another isolate. Below it the decode takes well under a
/// millisecond on a phone, less than starting an isolate (~1-2 ms) and handing the result over.
const offThreadJsonChars = 32 * 1024;

/// [text] decoded as JSON: inline when small, on another isolate when large (a YouTube page or a yt-dlp info
/// JSON is 0.1-5 MB, tens to hundreds of milliseconds on the UI thread: dropped frames while scrolling).
/// The result comes back without a copy (Isolate.exit).
Future<Object?> decodeJsonOffThread(String text, {int threshold = offThreadJsonChars}) =>
    parseOffThread(text, jsonDecode, threshold: threshold);

/// [parse] run on [text], on another isolate when the text is large. [parse] must be a top-level or static
/// function (a closure made in an instance method would carry `this` along, which often can't be sent).
Future<T> parseOffThread<T>(String text, T Function(String text) parse, {int threshold = offThreadJsonChars}) {
  if (text.length < threshold) {
    try {
      return Future.value(parse(text));
    } catch (e, s) {
      return Future.error(e, s);
    }
  }
  return Isolate.run(() => parse(text));
}
