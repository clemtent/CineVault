import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import '../api.dart';
import '../design/cv_sections.dart';
import '../i18n.dart';

/// Aperçu sans écriture, puis création de la playlist du compte connecté.
class PlaylistImportSheet extends StatefulWidget {
  const PlaylistImportSheet({super.key,required this.api});
  final Api api;
  @override
  State<PlaylistImportSheet> createState()=>_PlaylistImportSheetState();
}

class _PlaylistImportSheetState extends State<PlaylistImportSheet> {
  final _name=TextEditingController(),_url=TextEditingController(),_content=TextEditingController();
  String _filename='playlist.txt',_message='';
  Map<String,dynamic>? _preview;
  bool _busy=false;
  @override
  void dispose(){_name.dispose();_url.dispose();_content.dispose();super.dispose();}
  void _invalidate(String _){if(!_busy)setState(()=>_preview=null);}

  Future<void> _file() async {
    if(_busy)return;
    try {
      final file=await openFile(acceptedTypeGroups:[XTypeGroup(label:tr('Playlists'),extensions:['m3u','m3u8','csv','json','xspf','txt'],uniformTypeIdentifiers:['public.text','public.json','public.xml'])]);
      if(file==null)return;
      if(await file.length()>2*1024*1024){if(mounted)setState(()=>_message=tr('Le fichier dépasse 2 Mo.'));return;}
      final text=await file.readAsString();if(!mounted)return;
      setState((){_content.text=text;_url.clear();_filename=file.name;_preview=null;_message=tr('{file} · prêt à vérifier',{'file':_filename});});
    } catch (_){if(mounted)setState(()=>_message=tr('Le sélecteur de fichiers est indisponible. Colle un lien ou le texte de l’export.'));}
  }

  Future<void> _check() async {
    if(_busy)return;
    if(_url.text.trim().isEmpty&&_content.text.trim().isEmpty){setState(()=>_message=tr('Ajoute un lien, un fichier ou une liste de titres.'));return;}
    setState((){_busy=true;_message=tr('Recherche des correspondances…');_preview=null;});
    final result=await widget.api.plImportPreview(url:_url.text.trim(),content:_content.text,filename:_filename,name:_name.text.trim());
    if(!mounted)return;
    setState((){
      _busy=false;
      if(result['ok']==true){_preview=result;if(_name.text.trim().isEmpty)_name.text='${result['name']??''}';_message=((result['warnings'] as List?)??[]).join(' ');}
      else{_message='${result['error']??tr('Import impossible')}';}
    });
  }

  Future<void> _create() async {
    if(_busy||_preview==null)return;
    final ids=((_preview!['track_ids'] as List?)??[]).map((i)=>'$i').toList();if(ids.isEmpty)return;
    setState((){_busy=true;_message=tr('Création de ta playlist…');});
    final result=await widget.api.plImportConfirm(_name.text.trim(),ids);
    if(!mounted)return;
    if(result['ok']==true){Navigator.of(context).pop(result);return;}
    setState((){_busy=false;_message='${result['error']??tr('Création impossible')}';});
  }

  @override
  Widget build(BuildContext context){
    final f=CvTokens.of(context).format,report=_preview;
    final items=((report?['items'] as List?)??[]).whereType<Map>().toList();
    return Column(mainAxisSize:MainAxisSize.min,crossAxisAlignment:CrossAxisAlignment.stretch,children:[
      Text(tr('Spotify, Deezer, YouTube ou export de fichier. Vérifie les titres avant de créer ta playlist.'),style:CvType.bodySm(f).copyWith(color:CvColors.text2)),
      const SizedBox(height:CvSpace.s4),
      TextField(controller:_name,enabled:!_busy,onChanged:_invalidate,decoration:InputDecoration(labelText:tr('Nom de la playlist'),hintText:tr('Proposé automatiquement')),maxLength:80),
      const SizedBox(height:CvSpace.s2),
      TextField(controller:_url,enabled:!_busy,onChanged:(value){_content.clear();_filename='playlist.txt';_invalidate(value);},keyboardType:TextInputType.url,decoration:InputDecoration(labelText:tr('Lien de la playlist'),hintText:'https://open.spotify.com/playlist/…')),
      const SizedBox(height:CvSpace.s3),
      CvButton.secondary(label:tr('Choisir un fichier'),icon:Icons.upload_file_rounded,onPressed:_busy?null:_file),
      const SizedBox(height:CvSpace.s2),
      Text(tr('M3U, CSV, JSON, XSPF, TXT · 2 Mo maximum'),style:CvType.caption(f).copyWith(color:CvColors.text2)),
      ExpansionTile(tilePadding:EdgeInsets.zero,title:Text(tr('Ou coller une liste'),style:CvType.bodySm(f)),children:[TextField(controller:_content,enabled:!_busy,onChanged:(value){_url.clear();_filename='playlist.txt';_invalidate(value);},minLines:3,maxLines:6,decoration:InputDecoration(hintText:tr('Artiste — Titre, un morceau par ligne')))]),
      if(_message.isNotEmpty)Padding(padding:const EdgeInsets.symmetric(vertical:CvSpace.s3),child:Semantics(liveRegion:true,child:Text(_message,style:CvType.bodySm(f)))),
      if(report!=null)...[
        const SizedBox(height:CvSpace.s3),
        Text(tr('{matched} disponibles sur {total} · {missing} absents · {dups} doublons',{'matched':report['matched'],'total':report['total'],'missing':report['missing_count'],'dups':report['dups']}),style:CvType.bodySm(f).copyWith(fontWeight:FontWeight.w600)),
        const SizedBox(height:CvSpace.s2),
        SizedBox(height:items.length<4?items.length*68.0:220,child:ListView.builder(itemCount:items.length,itemBuilder:(context,index){final item=items[index];return ListTile(contentPadding:EdgeInsets.zero,leading:Icon(item['matched']==true?Icons.check_circle_outline_rounded:Icons.music_off_rounded,color:item['matched']==true?CvColors.accent:CvColors.text3),title:Text('${item['title']}',maxLines:2),subtitle:Text('${item['artist']} · ${item['duplicate']==true?tr('Doublon ignoré'):item['matched']==true?tr('Disponible'):tr('Absent de la bibliothèque')}',maxLines:2));})),
        const SizedBox(height:CvSpace.s2),
        Text(tr('L’ordre original est conservé. Les titres absents ne sont pas téléchargés automatiquement.'),style:CvType.caption(f).copyWith(color:CvColors.text2)),
      ],
      const SizedBox(height:CvSpace.s4),
      Wrap(alignment:WrapAlignment.end,spacing:CvSpace.s2,runSpacing:CvSpace.s2,children:[
        CvButton.ghost(label:tr('Annuler'),onPressed:()=>Navigator.of(context).pop()),
        CvButton.secondary(label:tr('Vérifier les titres'),loading:_busy&&report==null,onPressed:_busy?null:_check),
        if(report!=null&&(report['matched'] as num? ??0)>0)CvButton.accent(label:tr('Créer la playlist'),loading:_busy,onPressed:_busy?null:_create),
      ]),
    ]);
  }
}
