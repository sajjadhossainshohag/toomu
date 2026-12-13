import 'package:flutter_test/flutter_test.dart';
import 'package:toomu/app/core/utils/error_text.dart';
import 'package:toomu/app/data/providers/ytdlp/ytdlp_bridge.dart';
import 'package:toomu/app/services/ytdlp_service.dart';

/// YouTube limiting the user's network (HTTP 429, then "Sign in to confirm you're not a bot"): every client
/// fails the same way, and each extra try only keeps the limit going.
void main() {
  const err = 'WARNING: [youtube] IaTK3nSCmDo: Unable to download webpage: HTTP Error 429: Too Many Requests '
      '(caused by <HTTPError 429: Too Many Requests>)\n'
      'WARNING: [youtube] No title found in player responses; falling back to title from initial data.\n'
      "ERROR: [youtube] IaTK3nSCmDo: Sign in to confirm you're not a bot. Use --cookies-from-browser or --cookies "
      'for the authentication.';

  test('a network YouTube is rate limiting is not asked again with every other client', () {
    expect(YtDlpService.isRateLimited(err), isTrue);
    expect(YtDlpService.isRetryable(err), isFalse);
  });

  test('a bot check without a rate limit still tries the other clients (one of them often works)', () {
    const botOnly = "ERROR: [youtube] x: Sign in to confirm you're not a bot";
    expect(YtDlpService.isRateLimited(botOnly), isFalse);
    expect(YtDlpService.isRetryable(botOnly), isTrue);
  });

  test('the message says YouTube is limiting this network for a while and that signing in can help', () {
    final text = ErrorText.of(YtDlpException(err));
    expect(text, contains('too many requests'));
    expect(text, contains('Sign in to YouTube'));
  });
}
