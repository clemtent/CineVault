import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cinevault/src/design/cv_tv_volume_control.dart';
import 'package:cinevault/src/design/cv_tv_player_focus.dart';
import 'package:cinevault/src/design/cv_detail.dart';
import 'package:cinevault/src/responsive.dart' show DeviceProfile;
import 'package:cinevault/src/widgets.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('cinevault/device'), (_) async => {'isTv': true, 'touchscreen': false});
    await DeviceProfile.load();
  });

  testWidgets('Synopsis intégral : défilement D-pad et page, puis retour au bouton Fermer', (tester) async {
    tester.view.physicalSize = const Size(960,540); tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    final close = FocusNode(debugLabel: 'fermer test');
    await tester.pumpWidget(MaterialApp(theme: cvTheme(format: CvFormat.tv), home: Scaffold(
      body: SizedBox(width: 420, child: Column(children: [
        TextButton(focusNode: close, onPressed: () {}, child: const Text('Fermer')),
        Expanded(child: CvTvReadingPanel(title: 'Un film', overview: List.filled(80, 'Synopsis intégral.').join(' '),
          facts: const [('Réalisation', 'Dernier fait accessible')])),
      ])))));
    await tester.pumpAndSettle();
    final scroll = tester.widget<SingleChildScrollView>(find.byType(SingleChildScrollView)).controller!;
    expect(scroll.offset, 0);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown); await tester.pumpAndSettle();
    expect(scroll.offset, greaterThan(0));
    for (var i=0;i<30;i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.pageDown); await tester.pumpAndSettle();
    }
    expect(scroll.offset, scroll.position.maxScrollExtent);
    for (var i=0;i<30;i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.pageUp); await tester.pumpAndSettle();
    }
    expect(scroll.offset, 0);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp); await tester.pumpAndSettle();
    expect(close.hasPrimaryFocus, isTrue);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox()); close.dispose();
  });

  testWidgets('Volume : pas de 5 %, répétition et bornes 0–100 sans dépasser', (tester) async {
    var value=.5;
    await tester.pumpWidget(MaterialApp(theme: cvTheme(format: CvFormat.tv), home: Scaffold(
      body: StatefulBuilder(builder: (context, setState) => CvTvVolumeControl(value: value,
        onChanged: (v) => setState(() => value=v))))));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight); await tester.pump();
    expect(value, closeTo(.55, .001));
    // Rafale dans une seule frame : chaque touche doit compter.
    for(var i=0;i<3;i++) { await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft); }
    await tester.pump(); expect(value, closeTo(.40,.001));
    for(var i=0;i<25;i++) { await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight); await tester.pump(); }
    expect(value,1);
    for(var i=0;i<25;i++) { await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft); await tester.pump(); }
    expect(value,0); expect(find.text('0 %'), findsOneWidget); expect(tester.takeException(), isNull);
  });

  testWidgets('Lecteur : Informations entre Retour et Réglages, descente vers lecture', (tester) async {
    final nodes=List.generate(11, (i) => FocusNode(debugLabel:'node $i'));
    final [settings, exit, play, rewind, forward, scrub, actions, restart, episodes, info, _] = nodes;
    await tester.pumpWidget(MaterialApp(home: Focus(canRequestFocus:false, onKeyEvent: (_, event) =>
      event is KeyDownEvent && CvTvPlayerFocus.move(event.logicalKey, paused:false,
        settings:settings, info:info, exit:exit, play:play, rewind:rewind, forward:forward,
        scrub:scrub, actions:actions, restart:restart, episodes:episodes)
        ? KeyEventResult.handled : KeyEventResult.ignored,
      child: Column(children: [for(final node in nodes) Focus(focusNode:node, child:const SizedBox(height:20))]))));
    settings.requestFocus(); await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft); await tester.pump(); expect(info.hasPrimaryFocus,isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft); await tester.pump(); expect(exit.hasPrimaryFocus,isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight); await tester.pump(); expect(info.hasPrimaryFocus,isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown); await tester.pump(); expect(play.hasPrimaryFocus,isTrue);
    await tester.pumpWidget(const SizedBox()); for(final node in nodes) { node.dispose(); }
  });

  testWidgets('Fiche TV : Info ouvre le synopsis, Retour restaure le bouton initial', (tester) async {
    final node=FocusNode(debugLabel:'film informations');
    await tester.pumpWidget(MaterialApp(theme:cvTheme(format:CvFormat.tv), home: Builder(builder:(context) =>
      DetailScaffold(title:'Film', imageUrl:'', onInfo:() => showTvTitleInfo(context,title:'Synopsis complet',overview:'Une histoire.'),
        heroContent:CvFocusable(focusNode:node,autofocus:true,onTap:(){},child:const Text('Lire')),
        slivers:const[]))));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.info); await tester.pumpAndSettle();
    expect(find.text('Synopsis complet'),findsOneWidget);
    await tester.binding.handlePopRoute(); await tester.pumpAndSettle();
    expect(node.hasPrimaryFocus,isTrue); expect(tester.takeException(),isNull);
    await tester.pumpWidget(const SizedBox()); node.dispose();
  });
}
