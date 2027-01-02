import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:medxfer/platform/incoming_share.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('filterLaunchPaths strips flags and blanks while preserving order', () {
    expect(
      filterLaunchPaths(['--allow-firewall', '', '  ', r'C:\tmp\a.pdf', '-v', r'C:\tmp\b.mp4', r'C:\tmp\a.pdf']),
      [r'C:\tmp\a.pdf', r'C:\tmp\b.mp4'],
    );
  });

  test('normalizeLaunchPath decodes local file:// URIs and rejects remote hosts (#493)', () {
    expect(
      normalizeLaunchPath('file:///home/user/Ma%20vid%C3%A9o.mp4', windows: false),
      '/home/user/Ma vidéo.mp4',
    );
    expect(
      normalizeLaunchPath('file://localhost/tmp/doc%201.pdf', windows: false),
      '/tmp/doc 1.pdf',
    );
    expect(
      normalizeLaunchPath('file:///C:/Users/me/notes%201.txt', windows: true),
      r'C:\Users\me\notes 1.txt',
    );
    expect(normalizeLaunchPath('file://remote-host/share/file.bin', windows: false), isNull);
    expect(normalizeLaunchPath('file://[::1', windows: false), isNull);
    expect(normalizeLaunchPath('file:///tmp/%FF', windows: false), isNull);
    expect(
      filterLaunchPaths(['file:///tmp/a%20b.pdf', '/tmp/a b.pdf'], windows: false),
      ['/tmp/a b.pdf'],
    );
  });

  test('SharedItem.fromWire parses maps and plain paths safely', () {
    expect(
      SharedItem.fromWire({'path': 'content://media/1', 'name': 'photo.jpg', 'size': 4096}),
      const SharedItem(path: 'content://media/1', name: 'photo.jpg', size: 4096),
    );
    expect(
      SharedItem.fromWire({'path': '/tmp/report.pdf', 'name': '', 'size': -5}),
      const SharedItem(path: '/tmp/report.pdf', name: 'report.pdf', size: 0),
    );
    expect(
      SharedItem.fromWire(r'C:\Users\me\Desktop\notes.txt'),
      const SharedItem(path: r'C:\Users\me\Desktop\notes.txt', name: 'notes.txt', size: 0),
    );
    expect(SharedItem.fromWire({'path': '   ', 'name': 'x'}), isNull);
    expect(SharedItem.fromWire(42), isNull);
  });

  group('ChannelIncomingShare (#489)', () {
    const channel = MethodChannel('test/incoming-share');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

    tearDown(() => messenger.setMockMethodCallHandler(channel, null));

    test('takeInitial merges launch args and native items once without duplicates', () async {
      var calls = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls++;
        if (call.method == 'takeInitial') {
          return [
            {'path': r'C:\tmp\a.pdf', 'name': 'a.pdf', 'size': 10},
            {'path': 'content://media/42', 'name': 'clip.mp4', 'size': 2048},
          ];
        }
        return null;
      });

      final share = ChannelIncomingShare(channel: channel, initialArgs: ['--flag', r'C:\tmp\a.pdf']);
      addTearDown(share.dispose);

      final first = await share.takeInitial();
      expect(first, [
        const SharedItem(path: r'C:\tmp\a.pdf', name: 'a.pdf', size: 0),
        const SharedItem(path: 'content://media/42', name: 'clip.mp4', size: 2048),
      ]);
      expect(await share.takeInitial(), isEmpty);
      expect(calls, 1);
    });

    test('takeInitial ignores MissingPluginException and still returns launch args', () async {
      messenger.setMockMethodCallHandler(channel, null);
      final share = ChannelIncomingShare(channel: channel, initialArgs: [r'C:\tmp\file.bin']);
      addTearDown(share.dispose);

      expect(await share.takeInitial(), [const SharedItem(path: r'C:\tmp\file.bin', name: 'file.bin', size: 0)]);
    });

    test('incoming stream emits batches pushed from the platform channel', () async {
      final share = ChannelIncomingShare(channel: channel);
      addTearDown(share.dispose);

      final received = <List<SharedItem>>[];
      final sub = share.incoming.listen(received.add);
      addTearDown(sub.cancel);

      const codec = StandardMethodCodec();
      final bytes = codec.encodeMethodCall(
        const MethodCall('shared', [
          {'path': 'content://media/1', 'name': 'one.jpg', 'size': 120},
          r'C:\tmp\two.txt',
        ]),
      );
      await messenger.handlePlatformMessage(channel.name, bytes, (_) {});
      await Future<void>.delayed(Duration.zero);

      expect(received, [
        [
          const SharedItem(path: 'content://media/1', name: 'one.jpg', size: 120),
          const SharedItem(path: r'C:\tmp\two.txt', name: 'two.txt', size: 0),
        ],
      ]);
    });
  });
}
