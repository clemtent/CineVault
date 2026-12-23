import 'dart:async';

import 'package:cinevault/src/api.dart';
import 'package:cinevault/src/invitations.dart';
import 'package:cinevault/src/jam.dart';
import 'package:cinevault/src/screens/jam_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

class _JamApi extends Api {
  _JamApi() : super('https://session.example.test');
  final sent = <String>[];

  @override
  Future<Map<String, dynamic>> jamPost(String path, [Map<String, dynamic>? body]) async {
    sent.add('$path:${body?['code']}');
    return {'ok': false, 'error': 'Jam terminé.'};
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  test('les trois types ouvrent la forme native et l’URL publique', () {
    final codes = {CvInvitationKind.list: 'Ab_2-xy', CvInvitationKind.room: 'ACDEFG34', CvInvitationKind.jam: 'ACDG34'};
    for (final entry in codes.entries) {
      final native = 'cinevault://invite/${entry.key.name}?code=${entry.value}';
      final web = 'https://public.example.test/invitation/${entry.key.name}/${entry.value}';
      for (final url in [native, web]) {
        final invite = CvInvitation.parseLink(url);
        expect(invite?.kind, entry.key);
        expect(invite?.code, entry.value);
        expect(invite?.shareUrl(web), web);
        expect(invite?.shareUrl(null), isNull);
        expect(invite?.shareUrl(native), isNull);
      }
    }
  });

  test('anciens liens acceptés sans mélanger les types ni modifier les codes de liste', () {
    expect(CvInvitation.fromInput(CvInvitationKind.jam, 'https://example.test/#jam=acdG34')?.code, 'ACDG34');
    expect(CvInvitation.fromInput(CvInvitationKind.jam, ' acd g34 ')?.code, 'ACDG34');
    expect(CvInvitation.fromInput(CvInvitationKind.room, 'https://example.test/?cvRoom=acdefg34')?.code, 'ACDEFG34');
    expect(CvInvitation.fromInput(CvInvitationKind.list, 'https://example.test/?cvList=Ab_2-xy')?.code, 'Ab_2-xy');
    expect(CvInvitation.fromInput(CvInvitationKind.jam, 'cinevault://invite/list?code=ACDG34'), isNull);
    expect(CvInvitation.parseLink('cinevault://invite/jam?code=ACDG34&code=ABCDE3'), isNull);
    expect(CvInvitation.parseLink('cinevault://invite/jam?code=%C0%AF'), isNull);
  });

  test('le canal consomme une invitation à froid puis une seule fois à chaud', () async {
    const channel = MethodChannel('cinevault/invitations');
    final messages = binding.defaultBinaryMessenger;
    String? pending = 'cinevault://invite/list?code=Ab_2-xy';
    messages.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'take');
      final invite = pending;
      pending = null;
      return invite;
    });
    addTearDown(() {
      channel.setMethodCallHandler(null);
      messages.setMockMethodCallHandler(channel, null);
    });
    final received = <String>[];
    await CvInvitationChannel.listen((invite) => received.add(invite.code));
    pending = 'cinevault://invite/jam?code=ACDG34';
    Future<void> available() async {
      final response = Completer<void>();
      await messages.handlePlatformMessage(channel.name,
        const StandardMethodCodec().encodeMethodCall(const MethodCall('available')), (_) => response.complete());
      await response.future;
    }
    await available();
    await available();
    expect(received, ['Ab_2-xy', 'ACDG34']);
  });

  testWidgets('Jam préremplit un code et envoie seulement le code du lien collé', (tester) async {
    final api = _JamApi();
    JamController.instance.attach(api);
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: JamSheet(invitationCode: 'ACDG34'))));
    final field = find.byType(TextField);
    expect(tester.widget<TextField>(field).controller?.text, 'ACDG34');
    await tester.enterText(field, 'https://EXAMPLE.test/#jam=acdG34');
    await tester.tap(find.text('Rejoindre'));
    await tester.pump();
    expect(api.sent, ['join:ACDG34']);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('Jam copie le code et l’URL du serveur et signale un refus du presse-papiers', (tester) async {
    const url = 'https://public.example.test/invitation/jam/ACDG34';
    final jam = JamController.instance;
    jam.active = true;
    jam.state = {'code': 'ACDG34', 'invite_url': url};
    final clipboard = <String>[];
    var fail = false;
    final messages = binding.defaultBinaryMessenger;
    messages.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        if (fail) throw PlatformException(code: 'clipboard_refused');
        clipboard.add((call.arguments as Map)['text'] as String);
      }
      return null;
    });
    addTearDown(() {
      messages.setMockMethodCallHandler(SystemChannels.platform, null);
      jam.active = false;
      jam.state = null;
    });
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: SingleChildScrollView(child: JamSheet()))));
    await tester.tap(find.text('Copier le code'));
    await tester.pump();
    expect(clipboard, ['ACDG34']);
    await tester.tap(find.text('Copier le lien'));
    await tester.pump();
    expect(clipboard, ['ACDG34', url]);
    fail = true;
    await tester.tap(find.text('Copier le lien'));
    await tester.pump();
    expect(find.text('Le presse-papiers est indisponible.'), findsOneWidget);
    expect(clipboard, ['ACDG34', url]);
    await tester.pump(const Duration(seconds: 5));
  });
}
