import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../core/mikrotik/mikrotik_client.dart';
import '../../core/theme/nova_theme.dart';

class BroadcastDevicesScreen extends StatefulWidget {
  const BroadcastDevicesScreen({super.key});
  @override
  State<BroadcastDevicesScreen> createState()=>_BroadcastDevicesScreenState();
}
class _BroadcastDevicesScreenState extends State<BroadcastDevicesScreen>{
  final _search=TextEditingController();
  List<Map<String,String>> _rows=[];
  Set<String> _favorites={};
  final Map<String,String> _pings={};
  bool _busy=false,_favOnly=false;
  String _error='';
  int _limit=80;
  String get _scope=>MikroTikClient.instance.currentHost.isEmpty?'default':MikroTikClient.instance.currentHost;
  String get _favKey=>'nova_broadcast_favorites_$_scope';
  String get _historyKey=>'nova_broadcast_devices_$_scope';
  @override void initState(){super.initState();_initialize();}
  Future<void> _initialize() async { await _loadFavorites(); await _loadHistory(); await _load(); }
  Future<void> _loadHistory() async {
    final p=await SharedPreferences.getInstance();
    final raw=p.getString(_historyKey);
    if(raw==null||raw.isEmpty)return;
    try {
      final data=jsonDecode(raw) as List<dynamic>;
      final cached=data.whereType<Map>().map((x)=>Map<String,String>.from(x.map((k,v)=>MapEntry(k.toString(),v.toString())))).toList();
      if(mounted)setState(()=>_rows=cached);
    } catch (_) {}
  }
  @override void dispose(){_search.dispose();super.dispose();}
  Future<void> _loadFavorites()async{
    final p=await SharedPreferences.getInstance();
    if(mounted)setState(()=>_favorites=(p.getStringList(_favKey)??[]).toSet());
  }
  Future<void> _saveFavorites()async{
    final p=await SharedPreferences.getInstance();await p.setStringList(_favKey,_favorites.toList());
  }
  String _ip(Map<String,String> r){
    for(final v in [r['address4'],r['address']]){
      final m=RegExp(r'((?:\d{1,3}\.){3}\d{1,3})').firstMatch(v??'');
      if(m!=null)return m.group(1)!;
    }return '';
  }
  String _model(Map<String,String> r){
    final s=[r['board'],r['platform'],r['version'],r['identity']].join(' ').toLowerCase();
    if(RegExp(r'litebeam.{0,8}(5ac|ac)|lbe-5ac').hasMatch(s))return 'LiteBeam 5AC';
    if(RegExp(r'litebeam|lbe-m5|lbe-m').hasMatch(s))return 'LiteBeam M5';
    if(RegExp(r'powerbeam.{0,12}(5ac|ac)|pbe-5ac').hasMatch(s))return 'PowerBeam 5AC';
    if(RegExp(r'powerbeam.{0,12}(m5|400)|pbe-m5|pbe-400').hasMatch(s))return 'PowerBeam M5 400';
    if(RegExp(r'\blap\b.{0,8}ac|lap-120|lap-ac').hasMatch(s))return 'LAP AC';
    if(RegExp(r'nanostation|loco m5|loco5|loco-m').hasMatch(s))return 'NanoStation';
    if(RegExp(r'nanobeam|nbe-5|nbe-m').hasMatch(s))return 'NanoBeam';
    if(s.contains('rocket'))return 'Rocket';
    if(s.contains('unifi')||s.contains('uap-'))return 'UniFi';
    if(RegExp(r'mimosa|c5c|c5x|b5c|a5c').hasMatch(s))return 'Mimosa';
    if(RegExp(r'mikrotik|routerboard|chr|ccr\d|hap|rb\d|l009').hasMatch(s))return 'MikroTik';
    if(s.contains('starlink'))return 'Starlink';
    return 'أخرى';
  }
  String _key(Map<String,String> r){
    final mac=(r['mac-address']??'').trim().toUpperCase();
    return mac.isNotEmpty?mac:'${r['identity']??''}|${r['interface']??''}';
  }
  Future<void> _load()async{
    if(_busy)return;
    setState((){_busy=true;_error='';});
    try{
      final res=await MikroTikClient.instance.command('/ip/neighbor/print',{
        '.proplist':'identity,address,address4,mac-address,interface,board,platform,version,interface-name,age'
      },const Duration(seconds:25));
      if(!res.ok)throw Exception(res.error);
      final previous={for(final r in _rows)(r['_key']??_key(r)):r};
      final now=DateTime.now().millisecondsSinceEpoch.toString();
      final seen=<String>{};
      final rows=res.rows.map((source){
        final r=Map<String,String>.from(source);
        r['identity']=(r['identity']??'').trim().isEmpty?'جهاز غير مسمّى':r['identity']!.trim();
        r['_ip']=_ip(r);r['_model']=_model(r);r['_key']=_key(r);
        final key=r['_key']!;final old=previous[key]??{};
        seen.add(key);r['_active']='true';r['_firstSeen']=old['_firstSeen']??now;r['_lastSeen']=now;
        return r;
      }).toList();
      for(final entry in previous.entries){
        if(seen.contains(entry.key))continue;
        final old=Map<String,String>.from(entry.value);old['_active']='false';rows.add(old);
      }
      rows.sort((a,b){
        final active=(b['_active']=='true'?1:0).compareTo(a['_active']=='true'?1:0);
        return active!=0?active:(a['interface']??'').compareTo(b['interface']??'');
      });
      final prefs=await SharedPreferences.getInstance();
      await prefs.setString(_historyKey,jsonEncode(rows));
      if(mounted)setState((){_rows=rows;_limit=80;});
    }catch(e){if(mounted)setState(()=>_error=e.toString().replaceFirst('Exception: ',''));}
    finally{if(mounted)setState(()=>_busy=false);}
  }
  List<Map<String,String>> get _filtered{
    final q=_search.text.trim().toLowerCase();
    return _rows.where((r){
      if(_favOnly&&!_favorites.contains(r['_key']))return false;
      if(q.isEmpty)return true;
      return [r['identity'],r['_ip'],r['mac-address'],r['_model'],r['interface'],r['board'],r['version']]
        .join(' ').toLowerCase().contains(q);
    }).toList();
  }
  void _toggle(Map<String,String> r){
    final k=r['_key']??'';setState((){if(!_favorites.add(k)){_favorites.remove(k);}});_saveFavorites();
  }
  Future<void> _ping(Map<String,String> r)async{
    final ip=r['_ip']??'',k=r['_key']??'';
    if(ip.isEmpty){setState(()=>_pings[k]='لا يوجد IP');return;}
    setState(()=>_pings[k]='جارٍ الفحص…');
    final res=await MikroTikClient.instance.command('/ping',{'address':ip,'count':'4','size':'64'},const Duration(seconds:15));
    if(!mounted)return;if(!res.ok){setState(()=>_pings[k]=res.error);return;}
    final times=<double>[];
    for(final x in res.rows){
      final m=RegExp(r'([\d.]+)\s*(ms|us|s)?').firstMatch(x['time']??'');
      if(m==null||(x['status']??'').isNotEmpty)continue;
      var n=double.tryParse(m.group(1)!)??0;
      if(m.group(2)=='us')n/=1000;if(m.group(2)=='s')n*=1000;times.add(n);
    }
    final avg=times.isEmpty?null:times.reduce((a,b)=>a+b)/times.length;
    setState(()=>_pings[k]=avg==null?'لا يوجد رد • فقدان 100%':'متوسط ${avg.toStringAsFixed(1)} ms • فقدان ${(4-times.length)*25}%');
  }
  Future<void> _open(Map<String,String> r)async{
    final ip=r['_ip']??'';if(ip.isEmpty){showNovaToast(context,'لا يوجد عنوان IP للجهاز');return;}
    try{final ok=await launchUrl(Uri.parse('http://$ip'),mode:LaunchMode.externalApplication);
      if(!ok&&mounted)showNovaToast(context,'تعذر فتح صفحة الجهاز');
    }catch(_){if(mounted)showNovaToast(context,'تعذر فتح صفحة الجهاز');}
  }
  String _ago(String raw){final t=int.tryParse(raw)??0;if(t<=0)return 'وقت غير معروف';final m=DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(t)).inMinutes;if(m<1)return 'منذ لحظات';if(m<60)return 'منذ $m دقيقة';if(m<1440)return 'منذ ${m~/60} ساعة';return 'منذ ${m~/1440} يوم';}
  void _details(Map<String,String> r){
    final k=r['_key']??'';
    showModalBottomSheet<void>(context:context,isScrollControlled:true,backgroundColor:const Color(0xFF0D111B),
      shape:const RoundedRectangleBorder(borderRadius:BorderRadius.vertical(top:Radius.circular(24))),
      builder:(ctx)=>SafeArea(child:Padding(padding:const EdgeInsets.all(18),
        child:StatefulBuilder(builder:(ctx,setSheet)=>SingleChildScrollView(child:Column(crossAxisAlignment:CrossAxisAlignment.stretch,children:[
          Text(r['identity']??'جهاز بث',style:const TextStyle(color:NovaColors.goldLight,fontSize:18,fontWeight:FontWeight.w900)),
          const SizedBox(height:10),
          _spec('الموديل',r['_model']??'—'),_spec('IP',r['_ip']??'—'),_spec('MAC',r['mac-address']??'—'),
          _spec('الواجهة',r['interface']??'—'),_spec('اللوحة',r['board']??'—'),_spec('الإصدار',r['version']??'—'),_spec('الحالة',r['_active']=='true'?'نشط الآن':'نائم • ${_ago(r['_lastSeen']??'')}'),_spec('آخر ظهور',r['age']??'—'),
          if((_pings[k]??'').isNotEmpty)Text(_pings[k]!,style:const TextStyle(color:NovaColors.sky)),
          Wrap(spacing:8,runSpacing:8,children:[
            _action('فحص الاستجابة',Icons.speed,()async{await _ping(r);if(ctx.mounted)setSheet((){});}),
            _action('فتح صفحة الجهاز',Icons.open_in_browser,()=>_open(r)),
            _action('نسخ IP وMAC',Icons.copy,(){
              Clipboard.setData(ClipboardData(text:'IP: ${r['_ip']??''}\nMAC: ${r['mac-address']??''}'));showNovaToast(context,'تم نسخ البيانات');
            }),
            _action(_favorites.contains(k)?'إزالة من المفضلة':'إضافة للمفضلة',Icons.star,(){_toggle(r);if(ctx.mounted)setSheet((){});}),
          ]),
        ]))))));
  }
  Widget _spec(String a,String b)=>Padding(padding:const EdgeInsets.symmetric(vertical:6),child:Row(children:[
    SizedBox(width:100,child:Text(a,style:const TextStyle(color:NovaColors.muted))),
    Expanded(child:SelectableText(b.isEmpty?'—':b,textDirection:TextDirection.ltr,style:const TextStyle(color:NovaColors.text,fontWeight:FontWeight.w700))),
  ]));
  Widget _action(String s,IconData i,VoidCallback f)=>OutlinedButton.icon(onPressed:f,icon:Icon(i,size:17),label:Text(s),
    style:OutlinedButton.styleFrom(foregroundColor:NovaColors.goldLight,side:const BorderSide(color:NovaColors.borderGold)));
  Widget _card(Map<String,String> r){
    final k=r['_key']??'',fav=_favorites.contains(k);
    return NovaCard(onTap:()=>_details(r),padding:const EdgeInsets.all(12),radius:17,child:Row(children:[
      Container(width:46,height:46,decoration:BoxDecoration(borderRadius:BorderRadius.circular(14),border:Border.all(color:NovaColors.borderGold),
        gradient:const LinearGradient(colors:[Color(0xFF263248),Color(0xFF111827)])),
        child:const Icon(Icons.settings_input_antenna,color:NovaColors.goldLight)),
      const SizedBox(width:10),Expanded(child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
        Text(r['identity']??'جهاز غير مسمّى',maxLines:1,overflow:TextOverflow.ellipsis,style:const TextStyle(color:NovaColors.text,fontWeight:FontWeight.w900)),
        Text('${r['_model']} • ${r['interface']??'—'}',style:const TextStyle(color:NovaColors.muted,fontSize:11)),
        Text((r['_ip']??'').isEmpty?'بدون IP':r['_ip']!,textDirection:TextDirection.ltr,style:const TextStyle(color:NovaColors.sky,fontWeight:FontWeight.w800)),
        Text(r['_active']=='true'?'● نشط الآن':'○ نائم • ${_ago(r['_lastSeen']??'')}',style:TextStyle(color:r['_active']=='true'?NovaColors.online:NovaColors.muted,fontSize:10,fontWeight:FontWeight.w800)),
        if((_pings[k]??'').isNotEmpty)Text(_pings[k]!,style:const TextStyle(color:NovaColors.goldLight,fontSize:10)),
      ])),
      IconButton(onPressed:()=>_toggle(r),icon:Icon(fav?Icons.star:Icons.star_border,color:fav?NovaColors.goldLight:NovaColors.muted)),
    ]));
  }
  @override Widget build(BuildContext context){
    final list=_filtered,shown=list.take(_limit).toList();
    return Scaffold(backgroundColor:NovaColors.bg,appBar:AppBar(title:const Text('أجهزة البث والصحون',style:TextStyle(fontWeight:FontWeight.w900)),
      actions:[IconButton(onPressed:_busy?null:_load,icon:const Icon(Icons.refresh))]),
      body:NovaScaffoldBg(child:Column(children:[
        Padding(padding:const EdgeInsets.fromLTRB(14,12,14,6),child:NovaCard(padding:const EdgeInsets.symmetric(horizontal:12,vertical:3),
          child:TextField(controller:_search,onChanged:(_)=>setState(()=>_limit=80),style:const TextStyle(color:NovaColors.text),
            decoration:const InputDecoration(border:InputBorder.none,prefixIcon:Icon(Icons.search,color:NovaColors.goldLight),hintText:'بحث بالاسم أو IP أو MAC أو الموديل')))),
        Padding(padding:const EdgeInsets.symmetric(horizontal:14,vertical:5),child:Row(children:[
          Expanded(child:_tab('كل أجهزة البث',!_favOnly,()=>setState(()=>_favOnly=false))),
          const SizedBox(width:8),Expanded(child:_tab('المفضلة • ${_favorites.length}',_favOnly,()=>setState(()=>_favOnly=true))),
        ])),
        if(_busy)const LinearProgressIndicator(minHeight:2,color:NovaColors.goldLight),
        if(_error.isNotEmpty)Padding(padding:const EdgeInsets.all(12),child:Text(_error,style:const TextStyle(color:NovaColors.offline))),
        Expanded(child:_rows.isEmpty&&!_busy?Center(child:Text(_error.isEmpty?'لا توجد أجهزة مكتشفة':'تعذر جلب الأجهزة',style:const TextStyle(color:NovaColors.muted))):
          ListView.builder(padding:const EdgeInsets.fromLTRB(14,8,14,16),itemCount:shown.length+(list.length>_limit?1:0),
            itemBuilder:(ctx,i)=>i==shown.length?TextButton(onPressed:()=>setState(()=>_limit+=80),child:Text('عرض المزيد • ${list.length-_limit}')):
              Padding(padding:const EdgeInsets.only(bottom:8),child:_card(shown[i])))),
      ])),
      bottomNavigationBar:SafeArea(top:false,child:Container(decoration:const BoxDecoration(color:Color(0xF20A0E17),border:Border(top:BorderSide(color:NovaColors.borderGold))),
        padding:const EdgeInsets.symmetric(horizontal:12,vertical:6),child:Row(children:[
          Expanded(child:_tab('كل الأجهزة',!_favOnly,()=>setState(()=>_favOnly=false))),
          Expanded(child:_tab('الأجهزة المفضلة',_favOnly,()=>setState(()=>_favOnly=true))),
        ]))));
  }
  Widget _tab(String label,bool active,VoidCallback f)=>TextButton(onPressed:f,child:Text(label,maxLines:1,overflow:TextOverflow.ellipsis,
    style:TextStyle(color:active?NovaColors.goldLight:NovaColors.muted,fontWeight:FontWeight.w900,fontSize:12)));
}
