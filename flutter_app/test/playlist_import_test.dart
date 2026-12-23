import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cinevault/src/api.dart';
import 'package:cinevault/src/design/cv_sections.dart';
import 'package:cinevault/src/screens/playlist_import_sheet.dart';

class ImportApi extends Api {
  ImportApi():super('http://fixture.invalid');
  int previews=0,creations=0;
  List<String>? confirmed;
  Completer<Map<String,dynamic>>? pending;
  @override
  Future<Map<String,dynamic>> plImportPreview({String url='',String content='',String filename='playlist.txt',String name=''}) async {
    previews++;
    if(pending!=null)return pending!.future;
    return {'ok':true,'name':'Ma sélection','matched':2,'total':4,'dups':1,'missing_count':1,'track_ids':['b','a'],'warnings':[],
      'items':[{'title':'Titre B','artist':'Artiste B','matched':true},{'title':'Titre A','artist':'Artiste A','matched':true},{'title':'Absent','artist':'Autre','matched':false}]};
  }
  @override
  Future<Map<String,dynamic>> plImportConfirm(String name,List<String> ids) async {
    creations++;confirmed=ids;return {'ok':true,'name':name,'matched':ids.length,'id':42};
  }
}

Future<void> open(WidgetTester tester,ImportApi api,CvFormat format,Size size) async {
  tester.view.devicePixelRatio=1;tester.view.physicalSize=size;
  await tester.pumpWidget(MaterialApp(theme:cvTheme(format:format),home:Builder(builder:(context)=>Scaffold(body:TextButton(onPressed:()=>CvSheet.show<Map<String,dynamic>>(context,title:'Importer une playlist',builder:(_)=>PlaylistImportSheet(api:api)),child:const Text('Importer'))))));
  await tester.tap(find.text('Importer'));await tester.pumpAndSettle();
}

void main(){
  for(final entry in [(CvFormat.phone,const Size(390,844)),(CvFormat.tv,const Size(1280,720))]){
    testWidgets('Import ${entry.$1.name} : aperçu puis confirmation privée et ordre conservé',(tester) async {
      addTearDown(tester.view.resetPhysicalSize);final api=ImportApi();
      await open(tester,api,entry.$1,entry.$2);
      await tester.tap(find.text('Ou coller une liste'));await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).at(2),'Artiste — Titre');
      await tester.enterText(find.byType(TextField).at(1),'https://www.deezer.com/playlist/123');
      expect(tester.widget<TextField>(find.byType(TextField).at(2)).controller!.text,isEmpty);
      await tester.ensureVisible(find.text('Vérifier les titres'));await tester.tap(find.text('Vérifier les titres'));await tester.pumpAndSettle();
      expect(api.previews,1);expect(api.creations,0);expect(find.textContaining('2 disponibles sur 4'),findsOneWidget);
      await tester.ensureVisible(find.text('Créer la playlist'));await tester.tap(find.text('Créer la playlist'));await tester.pumpAndSettle();
      expect(api.creations,1);expect(api.confirmed,['b','a']);expect(find.byType(PlaylistImportSheet),findsNothing);expect(tester.takeException(),isNull);
    });
  }
  testWidgets('Fermer pendant la vérification ignore la réponse tardive sans création',(tester) async {
    addTearDown(tester.view.resetPhysicalSize);final api=ImportApi()..pending=Completer();
    await open(tester,api,CvFormat.phone,const Size(390,844));
    await tester.enterText(find.byType(TextField).at(1),'https://www.deezer.com/playlist/123');
    await tester.ensureVisible(find.text('Vérifier les titres'));await tester.tap(find.text('Vérifier les titres'));await tester.pump();
    await tester.ensureVisible(find.text('Annuler'));await tester.tap(find.text('Annuler'));await tester.pumpAndSettle();
    api.pending!.complete({'ok':true,'name':'Tardive','matched':1,'track_ids':['a']});await tester.pumpAndSettle();
    expect(api.creations,0);expect(find.byType(PlaylistImportSheet),findsNothing);expect(tester.takeException(),isNull);
  });
}
