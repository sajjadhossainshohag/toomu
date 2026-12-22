import 'dart:convert';
import 'dart:isolate';

import 'helpers_extension.dart';

/// Toomu: from this many characters on, YouTube's answers are parsed on another isolate (a search page takes
/// tens of milliseconds on a phone: dropped frames); below it starting an isolate costs more than the parse.
const _offThreadChars = 32 * 1024;

/// [parse] run on [text]; it must be a top-level or static function.
Future<T> parseOffThread<T>(String text, T Function(String text) parse) async =>
    text.length < _offThreadChars ? parse(text) : await Isolate.run(() => parse(text));

/// [text] decoded as a JSON object.
Future<JsonMap> decodeOffThread(String text) => parseOffThread(text, _decode);

JsonMap _decode(String text) => json.decode(text) as JsonMap;
