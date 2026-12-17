import 'dart:async';
import 'package:flutter/material.dart';
import '../../core/mikrotik/mikrotik_client.dart';
import '../../core/storage/nova_db.dart';
import '../../core/storage/router_store.dart';
import '../../core/theme/nova_theme.dart';
import '../../core/utils/router_parsers.dart';
import '../auth/login_screen.dart';
import '../billing/billing_screen.dart';
import '../hotspot/hotspot_screen.dart';
import '../pppoe/pppoe_screen.dart';
import '../towers/towers_screen.dart';
import '../broadcast/broadcast_devices_screen.dart';
import '../doctor/network_doctor_screen.dart';

class HomeScreen extends StatefulWidget {
  final RouterProfile routerProfile;
  final bool enableLivePolling;

  const HomeScreen({
    super.key,
    required this.routerProfile,
    this.enableLivePolling = true,
  });

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  String _identity = '';
  String _version = '';
  String _board = '';
  String _uptime = '';
  int _cpu = 0;
  int _ramPct = 0;
  String _voltage = '';
  String _temp = '';
  String _pingText = '—';
  String _pingState = 'جار القياس';
  double _ramUsedMb = 0;
  double _ramTotalMb = 0;
  int _pingTick = 0;

  int _pppActive = 0;
  int _pppTotal = 0;
  int _hsActive = 0;
  int _runningPorts = 0;
  int _towersCount = 0;
  double _monthIncome = 0;

  double _dlBps = 0;
  double _ulBps = 0;
  final List<double> _waveSamples = List<double>.filled(24, 0.0, growable: true);

  Map<String, (double rx, double tx)> _prevIfBytes = {};
  DateTime? _prevSnapAt;

  bool _loading = false;
  bool _paused = false;
  bool _tickBusy = false;
  String _error = '';
  Timer? _liveTimer;
  DateTime? _lastBackAt;

  @override
  void initState() {
    super.initState();
    _identity = widget.routerProfile.label;
    if (widget.enableLivePolling) {
      _refreshAll();
    }
  }

  @override
  void dispose() {
    _stopLive();
    super.dispose();
  }

  void _startLive() {
    _stopLive();
    if (!widget.enableLivePolling || _paused || !mounted) return;
    _liveTimer = Timer(const Duration(milliseconds: 1000), _liveTick);
  }

  void _stopLive() {
    _liveTimer?.cancel();
    _liveTimer = null;
  }

  Future<void> _refreshAll() async {
    if (_loading) return;
    _stopLive();
    setState(() {
      _loading = true;
      _error = '';
    });

    final api = MikroTikClient.instance;
    try {
      final idRes = await api.command('/system/identity/print');
      if (!idRes.ok) {
        if (mounted) {
          setState(() {
            _error = idRes.error;
            _loading = false;
          });
        }
        return;
      }
      final resRes = await api.command('/system/resource/print');
      final healthRes = await api.command('/system/health/print');
      final pppActRes = await api.command('/ppp/active/print', {'.proplist': '.id'});
      final pppSecRes = await api.command('/ppp/secret/print', {'.proplist': '.id,service'});
      final hsActRes = await api.command('/ip/hotspot/active/print', {'.proplist': '.id'});
      final ifRes = await api.command('/interface/print', {'.proplist': 'name,type,running,rx-byte,tx-byte'});

      // Local billing & towers summary
      final ym = fmtDateIso(DateTime.now()).substring(0, 7);
      final pays = await NovaDb.instance.getPayments(limit: 400);
      final mSum = pays
          .where((p) => p.createdAt.startsWith(ym))
          .fold<double>(0, (s, p) => s + p.amount);
      final customTowers = await NovaDb.instance.getCustomTowers();

      if (!mounted) return;

      final idName = idRes.rows.isNotEmpty ? (idRes.rows.first['name'] ?? '') : '';
      final resRow = resRes.rows.isNotEmpty ? resRes.rows.first : const <String, String>{};
      final totMem = parseNum(resRow['total-memory']);
      final freeMem = parseNum(resRow['free-memory']);
      final ramPct = totMem > 0 ? (((totMem - freeMem) / totMem) * 100).round().clamp(0, 100) : 0;

      String volt = '';
      String temp = '';
      for (final h in healthRes.rows) {
        final n = (h['name'] ?? '').toLowerCase();
        final v = h['value'] ?? '';
        if (n.contains('voltage') && v.isNotEmpty) volt = '${v}V';
        if (n.contains('temperature') && v.isNotEmpty && temp.isEmpty) temp = '$v°C';
        if (h['voltage'] != null && h['voltage']!.isNotEmpty) volt = '${h['voltage']}V';
        if (h['temperature'] != null && h['temperature']!.isNotEmpty) temp = '${h['temperature']}°C';
      }

      // Count physical running ports ONLY (exclude dynamic <pppoe-*> interfaces!)
      int physRunning = 0;
      final snap = <String, (double, double)>{};
      for (final r in ifRes.rows) {
        final name = r['name'] ?? '';
        final type = (r['type'] ?? '').toLowerCase();
        final running = isRouterTrue(r['running']);
        if (running && (type == 'ether' || type == 'sfp' || type == 'sfp-sfpplus' || type == 'combo' || type == 'vlan')) {
          physRunning++;
        }
        if (name.startsWith('<pppoe-') && name.endsWith('>')) {
          snap[name] = (parseNum(r['rx-byte']), parseNum(r['tx-byte']));
        }
      }
      _prevIfBytes = snap;
      _prevSnapAt = DateTime.now();

      final pppSecCount = pppSecRes.rows.where((r) {
        final svc = (r['service'] ?? 'any').toLowerCase();
        return svc.isEmpty || svc == 'any' || svc == 'pppoe';
      }).length;

      setState(() {
        _identity = idName.isNotEmpty ? idName : widget.routerProfile.label;
        _version = resRow['version'] ?? '';
        _board = resRow['board-name'] ?? '';
        _uptime = fmtUptimeAr(resRow['uptime']);
        _cpu = parseIntVal(resRow['cpu-load']).clamp(0, 100);
        _ramPct = ramPct;
        _ramTotalMb = totMem / 1048576.0;
        _ramUsedMb = (totMem - freeMem) / 1048576.0;
        _voltage = volt;
        _temp = temp;
        _pppActive = pppActRes.ok ? pppActRes.rows.length : _pppActive;
        _pppTotal = pppSecRes.ok ? pppSecCount : _pppTotal;
        _hsActive = hsActRes.ok ? hsActRes.rows.length : _hsActive;
        _runningPorts = physRunning;
        _monthIncome = mSum;
        _towersCount = customTowers.length;
        _loading = false;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = e.toString();
          _loading = false;
        });
      }
    } finally {
      _startLive();
    }
  }

  Future<void> _liveTick() async {
    if (!mounted || _paused || _tickBusy || _loading) return;
    _tickBusy = true;
    try {
      final api = MikroTikClient.instance;
      final ifRes = await api.command(
        '/interface/print',
        {'.proplist': 'name,rx-byte,tx-byte'},
        const Duration(seconds: 6),
      );
      final resRes = await api.command(
        '/system/resource/print',
        {'.proplist': 'cpu-load,uptime,total-memory,free-memory'},
        const Duration(seconds: 6),
      );

      if (!mounted || _paused) return;

      _pingTick++;
      if (_pingTick % 5 == 0) {
        try {
          final ping = await api.command(
            '/ping',
            {'address': '8.8.8.8', 'count': '1'},
            const Duration(seconds: 5),
          );
          if (mounted && ping.ok && ping.rows.isNotEmpty) {
            final row = ping.rows.first;
            final match = RegExp(r'([0-9.]+)\s*(ms|us|s)?').firstMatch(row['time'] ?? '');
            if (match != null && (row['status'] ?? '').isEmpty) {
              var value = double.tryParse(match.group(1)!) ?? 0;
              if (match.group(2) == 'us') value /= 1000;
              if (match.group(2) == 's') value *= 1000;
              setState(() {
                _pingText = value.toStringAsFixed(0);
                _pingState = value < 60 ? 'ممتاز' : 'متصل';
              });
            } else {
              setState(() {
                _pingText = '—';
                _pingState = 'لا يوجد رد';
              });
            }
          }
        } catch (_) {
          // Keep the dashboard polling loop alive if ping is unsupported.
        }
      }
      if (ifRes.ok) {
        final now = DateTime.now();
        final dt = _prevSnapAt != null
            ? (now.difference(_prevSnapAt!).inMilliseconds / 1000.0).clamp(0.4, 10.0)
            : 1.0;

        double sumDl = 0;
        double sumUl = 0;
        final nextSnap = <String, (double, double)>{};
        int activeIfCount = 0;

        for (final r in ifRes.rows) {
          final name = r['name'] ?? '';
          if (!name.startsWith('<pppoe-') || !name.endsWith('>')) continue;
          activeIfCount++;
          final rx = parseNum(r['rx-byte']);
          final tx = parseNum(r['tx-byte']);
          nextSnap[name] = (rx, tx);
          final prev = _prevIfBytes[name];
          if (prev != null) {
            final dTx = tx >= prev.$2 ? (tx - prev.$2) : 0.0;
            final dRx = rx >= prev.$1 ? (rx - prev.$1) : 0.0;
            sumDl += (dTx * 8.0) / dt;
            sumUl += (dRx * 8.0) / dt;
          }
        }

        _prevIfBytes = nextSnap;
        _prevSnapAt = now;

        final resRow = resRes.ok && resRes.rows.isNotEmpty ? resRes.rows.first : null;
        setState(() {
          _dlBps = sumDl;
          _ulBps = sumUl;
          if (activeIfCount > 0) _pppActive = activeIfCount;
          _waveSamples.add(sumDl / 1000000.0);
          if (_waveSamples.length > 24) _waveSamples.removeAt(0);
          if (resRow != null) {
            _cpu = parseIntVal(resRow['cpu-load']).clamp(0, 100);
            _uptime = fmtUptimeAr(resRow['uptime']);
            final tm = parseNum(resRow['total-memory']);
            final fm = parseNum(resRow['free-memory']);
            if (tm > 0) { _ramPct = (((tm - fm) / tm) * 100).round().clamp(0, 100); _ramTotalMb = tm / 1048576.0; _ramUsedMb = (tm - fm) / 1048576.0; }
          }
        });
      }
    } catch (_) {
      // Keep live loop resilient without crashing UI
    } finally {
      _tickBusy = false;
      if (mounted && !_paused) {
        _liveTimer = Timer(const Duration(milliseconds: 1000), _liveTick);
      }
    }
  }

  Future<void> _openRoute(Widget screen) async {
    _paused = true;
    _stopLive();
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => screen));
    if (!mounted) return;
    _paused = false;
    _refreshAll();
  }

  void _switchRouter() {
    _stopLive();
    MikroTikClient.instance.disconnect();
    Navigator.of(context).pushReplacement(
      MaterialPageRoute(builder: (_) => const LoginScreen(autoConnect: false)),
    );
  }

  void _showQuickMenu(){showModalBottomSheet<void>(context:context,backgroundColor:NovaColors.surface2,
    builder:(ctx)=>SafeArea(child:Padding(padding:const EdgeInsets.all(16),child:Wrap(spacing:8,runSpacing:8,children:[
      _quick(ctx,'البرودباند',Icons.people_alt_rounded,const PppoeScreen()),_quick(ctx,'الهوتسبوت',Icons.wifi_tethering_rounded,const HotspotScreen()),
      _quick(ctx,'الأبراج',Icons.cell_tower_rounded,const TowersScreen()),_quick(ctx,'الصحون',Icons.settings_input_antenna_rounded,const BroadcastDevicesScreen()),
      _quick(ctx,'طبيب الشبكة',Icons.health_and_safety_rounded,const NetworkDoctorScreen()),_quick(ctx,'التحصيل',Icons.account_balance_wallet_rounded,const BillingScreen()),
    ]))));}
  Widget _quick(BuildContext c,String t,IconData i,Widget p)=>SizedBox(width:(MediaQuery.of(c).size.width-50)/2,
    child:OutlinedButton.icon(onPressed:(){Navigator.pop(c);_openRoute(p);},icon:Icon(i,color:NovaColors.goldLight),
      label:Text(t,style:const TextStyle(color:NovaColors.text))));
  void _showAlerts(){showModalBottomSheet<void>(context:context,backgroundColor:NovaColors.surface2,
    builder:(c)=>SafeArea(child:Padding(padding:const EdgeInsets.all(18),child:Text(_error.isEmpty?'لا توجد تنبيهات حالياً':_error,
      style:const TextStyle(color:NovaColors.text)))));}
  @override Widget build(BuildContext context){
    final dl=fmtSpeedParts(_dlBps),ul=fmtSpeedParts(_ulBps),small=MediaQuery.of(context).size.width<380,g=small?8.0:10.0;
    return PopScope(canPop:false,onPopInvokedWithResult:(didPop,_){if(didPop)return;final n=DateTime.now();
      if(_lastBackAt==null||n.difference(_lastBackAt!).inSeconds>2){_lastBackAt=n;showNovaToast(context,'اضغط رجوع مرة ثانية للخروج من التطبيق');}else{Navigator.of(context).maybePop();}},
      child:Scaffold(backgroundColor:NovaColors.bg,body:NovaScaffoldBg(child:SafeArea(child:RefreshIndicator(
        color:NovaColors.goldLight,backgroundColor:NovaColors.surface2,onRefresh:_refreshAll,
        child:SingleChildScrollView(physics:const AlwaysScrollableScrollPhysics(),padding:const EdgeInsets.fromLTRB(14,10,14,28),
          child:Column(crossAxisAlignment:CrossAxisAlignment.stretch,children:[
            Row(children:[
              _topAction(Icons.logout_rounded,'تبديل الراوتر',_switchRouter),SizedBox(width:g/1.4),
              _topAction(Icons.notifications_none_rounded,'التنبيهات',_showAlerts),SizedBox(width:g/1.4),
              _topAction(Icons.wb_sunny_outlined,'تحديث',_refreshAll),SizedBox(width:g/1.4),
              _topAction(Icons.search_rounded,'الأقسام',_showQuickMenu),const Spacer(),
              Flexible(child:Text(_identity,maxLines:1,overflow:TextOverflow.ellipsis,textDirection:TextDirection.ltr,
                style:const TextStyle(color:NovaColors.text,fontSize:19,fontWeight:FontWeight.w900))),
              const SizedBox(width:9),InkWell(onTap:_showQuickMenu,child:Container(width:52,height:52,
                decoration:BoxDecoration(gradient:const LinearGradient(colors:[Color(0xFFF6E4B0),Color(0xFFD4AF6A),Color(0xFF9A7428)]),borderRadius:BorderRadius.circular(17)),
                child:const Icon(Icons.grid_view_rounded,color:Color(0xFF241A06),size:26))),
            ]),
            if(_error.isNotEmpty)Padding(padding:const EdgeInsets.only(top:9),child:Text(_error,style:const TextStyle(color:NovaColors.offline,fontSize:11))),
            const SizedBox(height:15),
            SizedBox(height:small?366:382,child:Row(crossAxisAlignment:CrossAxisAlignment.stretch,children:[
              Expanded(child:Column(children:[
                Expanded(flex:12,child:_dashTile(const LinearGradient(colors:[Color(0xFFF5E4B2),Color(0xFFD4AF6A),Color(0xFF9A7428)]),
                  child:Column(mainAxisAlignment:MainAxisAlignment.center,children:[
                    const Text('المعالج',style:TextStyle(color:Color(0xFF241A06),fontSize:13,fontWeight:FontWeight.w800)),
                    Text('$_cpu%',style:const TextStyle(color:Color(0xFF241A06),fontSize:48,fontWeight:FontWeight.w300)),
                    Text((_board.isEmpty?'RouterOS':_board)+' • '+(_version.isEmpty?'—':_version),maxLines:1,overflow:TextOverflow.ellipsis,
                      style:const TextStyle(color:Color(0xFF241A06),fontSize:10)),const SizedBox(height:7),
                    SizedBox(height:22,child:CustomPaint(painter:_LiveWavePainter(_waveSamples),size:const Size(double.infinity,22))),
                  ]))),
                SizedBox(height:g),Expanded(flex:6,child:_dashTile(const LinearGradient(colors:[Color(0xFF5936A2),Color(0xFF321B70)]),
                  child:Column(mainAxisAlignment:MainAxisAlignment.center,children:[const Text('مدة التشغيل',style:TextStyle(color:Color(0xFFE0D4FF),fontSize:12)),
                    const SizedBox(height:7),Text(_uptime.isEmpty?'—':_uptime,maxLines:1,overflow:TextOverflow.ellipsis,style:const TextStyle(color:Colors.white,fontSize:15,fontWeight:FontWeight.w900))]))),
                SizedBox(height:g),Expanded(flex:6,child:_dashTile(const LinearGradient(colors:[Color(0xFF202630),Color(0xFF090D15)]),
                  child:Column(mainAxisAlignment:MainAxisAlignment.center,children:[
                    Text(_board.isEmpty?'جهاز MikroTik':_board,maxLines:1,overflow:TextOverflow.ellipsis,textDirection:TextDirection.ltr,style:const TextStyle(color:NovaColors.text,fontSize:13,fontWeight:FontWeight.w900)),
                    Text(_version.isEmpty?'RouterOS':_version,textDirection:TextDirection.ltr,style:const TextStyle(color:NovaColors.goldLight,fontSize:12)),
                  ]))),
                SizedBox(height:g),Expanded(flex:7,child:_dashTile(const LinearGradient(colors:[Color(0xFF202630),Color(0xFF0B1019)]),
                  child:Column(mainAxisAlignment:MainAxisAlignment.center,children:[
                    Text('الذاكرة $_ramUsedMb / $_ramTotalMb م.ب',style:const TextStyle(color:NovaColors.muted,fontSize:10)),
                    const SizedBox(height:10),ClipRRect(borderRadius:BorderRadius.circular(30),child:Stack(children:[
                      Container(height:22,color:const Color(0x33252B38)),
                      FractionallySizedBox(widthFactor:(_ramPct/100).clamp(0.0,1.0),child:Container(height:22,decoration:const BoxDecoration(
                        gradient:LinearGradient(colors:[Color(0xFF9A7428),Color(0xFFF6E4B0)]),borderRadius:BorderRadius.all(Radius.circular(30))))),
                      Positioned.fill(child:Center(child:Text('$_ramPct%',style:const TextStyle(color:Color(0xFF241A06),fontWeight:FontWeight.w900,fontSize:11)))),
                    ])),
                  ]))),
              ])),
              SizedBox(width:g),
              Expanded(child:Column(children:[
                SizedBox(height:small?108:116,child:Row(children:[
                  Expanded(child:_dashTile(const LinearGradient(colors:[Color(0xFFB95725),Color(0xFF813A20)]),
                    child:Column(mainAxisAlignment:MainAxisAlignment.center,children:[
                      Text(_temp.isEmpty?'—':_temp.replaceAll('°C',''),style:const TextStyle(color:Colors.white,fontSize:39,fontWeight:FontWeight.w300)),
                      const Text('مئوية',style:TextStyle(color:Color(0xFFFFD9C4),fontSize:11)),
                    ]))),
                  SizedBox(width:g),Expanded(child:_dashTile(const LinearGradient(colors:[Color(0xFF08745F),Color(0xFF064A42)]),
                    child:Column(mainAxisAlignment:MainAxisAlignment.center,children:[
                      const Text('●  بنج 8.8.8.8',style:TextStyle(color:Color(0xFFD7FFF0),fontSize:10,fontWeight:FontWeight.w800)),
                      const SizedBox(height:8),Text(_pingText,style:const TextStyle(color:Colors.white,fontSize:31,fontWeight:FontWeight.w900)),
                      Text(_pingState,style:const TextStyle(color:Color(0xFFB9F4DF),fontSize:10)),
                    ]))),
                ])),
                SizedBox(height:g),Expanded(flex:18,child:_dashTile(const LinearGradient(colors:[Color(0xFF176A91),Color(0xFF0B4566),Color(0xFF063047)]),
                  child:Column(mainAxisAlignment:MainAxisAlignment.center,children:[
                    const Text('سرعة الإنترنت',style:TextStyle(color:Color(0xFFD5EFFF),fontSize:12)),
                    const SizedBox(height:7),Row(mainAxisAlignment:MainAxisAlignment.center,crossAxisAlignment:CrossAxisAlignment.baseline,textBaseline:TextBaseline.alphabetic,children:[
                      Text(dl.value,style:const TextStyle(color:Colors.white,fontSize:29,fontWeight:FontWeight.w300)),
                      const SizedBox(width:5),Text(dl.unit,style:const TextStyle(color:Color(0xFFD5EFFF),fontSize:12)),
                    ]),
                    const SizedBox(height:6),Text('↑ '+ul.value+' '+ul.unit,style:const TextStyle(color:Colors.white,fontSize:13,fontWeight:FontWeight.w800)),
                    const Spacer(),SizedBox(height:55,child:CustomPaint(painter:_LiveWavePainter(_waveSamples),size:const Size(double.infinity,55))),
                  ]))),
                SizedBox(height:g),Expanded(flex:7,child:Row(children:[
                  Expanded(child:_dashButton(Icons.speed_rounded,'فحص الشبكة',()=>_openRoute(const NetworkDoctorScreen()))),
                  SizedBox(width:g),Expanded(child:_dashButton(Icons.tune_rounded,'الأقسام',_showQuickMenu)),
                ])),
              ])),
            ])),
            const SizedBox(height:12),
            NovaCard(padding:const EdgeInsets.symmetric(horizontal:13,vertical:14),radius:22,borderColor:NovaColors.borderStrong,
              child:Row(children:[Container(width:8,height:8,decoration:const BoxDecoration(color:NovaColors.gold,shape:BoxShape.circle)),
                const SizedBox(width:9),Expanded(child:Text('وقت الجهاز: '+DateTime.now().toString().substring(0,19),textAlign:TextAlign.center,
                  style:const TextStyle(color:NovaColors.muted,fontSize:11,fontWeight:FontWeight.w700))),
                const NovaTag(text:'LIVE',color:NovaColors.online,bgColor:NovaColors.onlineBg)])),
            const SizedBox(height:22),
            Center(child:InkWell(onTap:()=>_openRoute(const NetworkDoctorScreen()),borderRadius:BorderRadius.circular(200),
              child:SizedBox(width:small?174:184,height:small?174:184,child:Stack(alignment:Alignment.center,children:[
                Container(decoration:BoxDecoration(shape:BoxShape.circle,border:Border.all(color:NovaColors.borderGold))),
                Container(width:small?156:166,height:small?156:166,padding:const EdgeInsets.all(3),
                  decoration:BoxDecoration(shape:BoxShape.circle,gradient:const LinearGradient(colors:[Color(0xFFF6E4B0),Color(0xFFD4AF6A),Color(0xFF9A7428)]),boxShadow:[BoxShadow(color:NovaColors.gold.withAlpha(65),blurRadius:34)]),
                  child:Container(decoration:const BoxDecoration(shape:BoxShape.circle,color:Color(0xFF07090E)),
                    child:const Center(child:Text('البحث عن المشاكل',textAlign:TextAlign.center,style:TextStyle(color:NovaColors.goldLight,fontSize:18,fontWeight:FontWeight.w900))))),
                Positioned(right:0,bottom:0,child:Container(padding:const EdgeInsets.symmetric(horizontal:13,vertical:13),
                  decoration:BoxDecoration(gradient:const LinearGradient(colors:[Color(0xFFF6E4B0),Color(0xFFD4AF6A)]),borderRadius:BorderRadius.circular(18),border:Border.all(color:Color(0xFF090C12),width:3)),
                  child:const Text('تشخيص ذكي',style:TextStyle(color:Color(0xFF241A06),fontWeight:FontWeight.w900,fontSize:12)))),
              ])))),
            const SizedBox(height:8),
            Align(alignment:AlignmentDirectional.centerEnd,child:InkWell(
              onTap:()=>showNovaToast(context,'وحدة درع الطبقة الثانية لم تُنقل إلى QQ بعد'),
              borderRadius:BorderRadius.circular(22),
              child:Container(padding:const EdgeInsets.symmetric(horizontal:18,vertical:13),
                decoration:BoxDecoration(gradient:const LinearGradient(colors:[Color(0xFF4C3A16),Color(0xFF17130B)]),
                  borderRadius:BorderRadius.circular(22),border:Border.all(color:NovaColors.goldLight,width:1.2),
                  boxShadow:[BoxShadow(color:NovaColors.gold.withAlpha(35),blurRadius:16)]),
                child:const Text('درع الطبقة الثانية',style:TextStyle(color:NovaColors.goldLight,fontWeight:FontWeight.w900,fontSize:13))),
            )),
            const SizedBox(height:14),
            const Text('خدمات Nova الرئيسية',style:TextStyle(color:NovaColors.goldLight,fontSize:16,fontWeight:FontWeight.w900)),
            const SizedBox(height:5),
            const Text('كل أزرار Nova الأصلية — نفعّل الوحدات بالتتابع',style:TextStyle(color:NovaColors.muted,fontSize:11,fontWeight:FontWeight.w600)),
            const SizedBox(height:12),
            Wrap(spacing:10,runSpacing:10,children:[
              _novaServiceTile('الأكتف','الجلسات النشطة',Icons.people_alt_rounded,'act',NovaColors.online),
              _novaServiceTile('البرودباند','إدارة مشتركي PPPoE',Icons.router_rounded,'ppp',NovaColors.goldLight),
              _novaServiceTile('يوزر منجر','إدارة User Manager',Icons.manage_accounts_rounded,'um',NovaColors.sky),
              _novaServiceTile('هوتسبوت','الكروت والبطاقات',Icons.wifi_tethering_rounded,'hot',NovaColors.online),
              _novaServiceTile('الإضافات و CLI','أدوات وأوامر الراوتر',Icons.terminal_rounded,'tools',NovaColors.goldLight),
              _novaServiceTile('نسخة ومزامنة DB','النسخ الاحتياطي والمزامنة',Icons.storage_rounded,'bk',NovaColors.sky),
              _novaServiceTile('المبيعات والمعتمدين','المبيعات وحسابات المعتمدين',Icons.query_stats_rounded,'sales',NovaColors.online),
              _novaServiceTile('الإشعارات والأمان','التنبيهات والحماية',Icons.notifications_active_rounded,'notif',NovaColors.goldLight),
              _novaServiceTile('الأبراج SNMP','مراقبة الأبراج',Icons.cell_tower_rounded,'nb',NovaColors.sky),
              _novaServiceTile('واتساب وشام كاش','التواصل والتحصيل',Icons.chat_rounded,'wa',NovaColors.online),
              _novaServiceTile('رادار الأعطال','تشخيص الشبكة',Icons.radar_rounded,'radar',NovaColors.offline),
              _novaServiceTile('المحرك الذاتي 24/7','المراقبة والأتمتة',Icons.memory_rounded,'auto',NovaColors.goldLight),
              _novaServiceTile('محلّل حوالات شام كاش','تحليل رسالة الحوالة',Icons.receipt_long_rounded,'payParse',NovaColors.online),
              _novaServiceTile('الواجهات و Multi-WAN / PCC','إدارة WAN وتوزيع الأحمال',Icons.account_tree_rounded,'wan',NovaColors.sky),
            ]),
          ])))))),
    );
  }
  void _openNovaService(String key) {
    switch (key) {
      case 'act':
      case 'ppp':
        _openRoute(const PppoeScreen());
        break;
      case 'hot':
        _openRoute(const HotspotScreen());
        break;
      case 'sales':
        _openRoute(const BillingScreen());
        break;
      case 'nb':
        _openRoute(const TowersScreen());
        break;
      case 'radar':
        _openRoute(const NetworkDoctorScreen());
        break;
      case 'notif':
        _showAlerts();
        break;
      default:
        showNovaToast(context, 'هذه الوحدة ظاهرة وجاهزة للربط — سنفعّلها في المرحلة التالية');
    }
  }

  Widget _novaServiceTile(String title, String subtitle, IconData icon, String key, Color accent) {
    final width = (MediaQuery.of(context).size.width - 38) / 2;
    return SizedBox(
      width: width,
      child: NovaCard(
        onTap: () => _openNovaService(key),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
        radius: 20,
        borderColor: accent.withAlpha(82),
        gradient: const LinearGradient(
          begin: Alignment.topRight,
          end: Alignment.bottomLeft,
          colors: [Color(0xFF1A1D27), Color(0xFF10131C), Color(0xFF090C13)],
        ),
        child: Row(children: [
          Container(
            width: 49, height: 49,
            decoration: BoxDecoration(
              gradient: LinearGradient(begin:Alignment.topLeft,end:Alignment.bottomRight,
                colors:[accent.withAlpha(48),accent.withAlpha(12)]),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: accent.withAlpha(145), width: 1.1),
              boxShadow:[BoxShadow(color:accent.withAlpha(24),blurRadius:13,spreadRadius:-2)],
            ),
            child: Icon(icon, color: accent, size: 25),
          ),
          const SizedBox(width: 10),
          Expanded(child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment:MainAxisAlignment.center,
            children: [
              Text(title, maxLines: 2, overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Color(0xFFFFF8E8), fontSize: 12.5, height:1.2, fontWeight: FontWeight.w900)),
              const SizedBox(height: 5),
              Text(subtitle, maxLines: 2, overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Color(0xFFAAA99F), fontSize: 9.5, height:1.2, fontWeight: FontWeight.w600)),
            ],
          )),
          const Icon(Icons.chevron_left_rounded, color: NovaColors.goldLight, size: 19),
        ]),
      ),
    );
  }

  Widget _topAction(IconData i,String tip,VoidCallback f)=>Tooltip(message:tip,child:InkWell(onTap:f,borderRadius:BorderRadius.circular(15),
    child:Container(width:42,height:42,decoration:BoxDecoration(color:const Color(0xFF0D111B),borderRadius:BorderRadius.circular(15),border:Border.all(color:NovaColors.borderGold)),
      child:Icon(i,color:NovaColors.goldLight,size:20))));
  Widget _dashTile(Gradient grad,{required Widget child})=>Container(
    width:double.infinity,
    decoration:BoxDecoration(
      gradient:grad,
      borderRadius:BorderRadius.circular(23),
      border:Border.all(color:Colors.white.withAlpha(42),width:0.9),
      boxShadow:[
        BoxShadow(color:Colors.black.withAlpha(105),blurRadius:20,offset:const Offset(0,9)),
        BoxShadow(color:NovaColors.gold.withAlpha(10),blurRadius:18,spreadRadius:-4),
      ],
    ),
    clipBehavior:Clip.antiAlias,
    child:Stack(children:[
      Positioned.fill(child:IgnorePointer(child:DecoratedBox(decoration:BoxDecoration(
        gradient:LinearGradient(begin:Alignment.topLeft,end:Alignment.bottomCenter,
          colors:[Colors.white.withAlpha(34),Colors.white.withAlpha(5),Colors.transparent],
          stops:const [0,0.24,0.72]),
      )))),
      Padding(padding:const EdgeInsets.all(10),
        child:DefaultTextStyle(style:const TextStyle(color:Colors.white),child:child)),
    ]),
  );
  Widget _dashButton(IconData i,String t,VoidCallback f)=>InkWell(onTap:f,borderRadius:BorderRadius.circular(22),
    child:Container(decoration:BoxDecoration(gradient:const LinearGradient(colors:[Color(0xFF101722),Color(0xFF080D15)]),borderRadius:BorderRadius.circular(22),border:Border.all(color:NovaColors.borderGold)),
      child:Column(mainAxisAlignment:MainAxisAlignment.center,children:[Icon(i,color:NovaColors.goldLight,size:25),const SizedBox(height:7),Text(t,style:const TextStyle(color:NovaColors.text,fontSize:11,fontWeight:FontWeight.w900))])));
}

class _MiniMetric extends StatelessWidget {
  final String label;
  final String value;
  final double progress;
  final Color color;

  const _MiniMetric({
    required this.label,
    required this.value,
    required this.progress,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 8),
      decoration: BoxDecoration(
        color: const Color(0xFF0A0E17),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: NovaColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: const TextStyle(color: NovaColors.dim, fontSize: 10, fontWeight: FontWeight.w700), maxLines: 1, overflow: TextOverflow.ellipsis),
          const SizedBox(height: 3),
          LtrText(value, style: TextStyle(color: color, fontSize: 12.5, fontWeight: FontWeight.w900), maxLines: 1, overflow: TextOverflow.ellipsis),
          const SizedBox(height: 5),
          ClipRRect(
            borderRadius: BorderRadius.circular(99),
            child: LinearProgressIndicator(
              value: progress.clamp(0.05, 1.0),
              minHeight: 3.5,
              backgroundColor: const Color(0x18FFFFFF),
              valueColor: AlwaysStoppedAnimation<Color>(color),
            ),
          ),
        ],
      ),
    );
  }
}

class _StatTile extends StatelessWidget {
  final String value;
  final String label;
  final Color accent;

  const _StatTile({required this.value, required this.label, required this.accent});

  @override
  Widget build(BuildContext context) {
    return NovaCard(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
      radius: 16,
      child: Column(
        children: [
          LtrText(
            value,
            style: TextStyle(color: accent, fontSize: 24, fontWeight: FontWeight.w900),
          ),
          const SizedBox(height: 4),
          Text(
            label,
            style: const TextStyle(color: NovaColors.textSub, fontSize: 12, fontWeight: FontWeight.w700),
          ),
        ],
      ),
    );
  }
}

class _NavTile extends StatelessWidget {
  final String title;
  final String subtitle;
  final String badge;
  final Color badgeColor;
  final IconData icon;
  final VoidCallback onTap;

  const _NavTile({
    required this.title,
    required this.subtitle,
    required this.badge,
    required this.badgeColor,
    required this.icon,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return NovaCard(
      onTap: onTap,
      padding: const EdgeInsets.all(14),
      borderColor: NovaColors.borderStrong,
      radius: 18,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  gradient: const LinearGradient(
                    begin: Alignment.topRight,
                    end: Alignment.bottomLeft,
                    colors: [Color(0x36F5DA82), Color(0x12A67F1B)],
                  ),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: NovaColors.borderGold, width: 1),
                ),
                child: Icon(icon, color: NovaColors.goldLight, size: 23),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: NovaTag(
                    text: badge,
                    color: badgeColor,
                    bgColor: badgeColor.withAlpha(32),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Text(
            title,
            style: const TextStyle(color: NovaColors.text, fontSize: 16, fontWeight: FontWeight.w900),
          ),
          const SizedBox(height: 3),
          Text(
            subtitle,
            style: const TextStyle(color: NovaColors.muted, fontSize: 11.5, fontWeight: FontWeight.w600),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
  }
}

class _LiveWavePainter extends CustomPainter {
  final List<double> samples;
  _LiveWavePainter(this.samples);

  @override
  void paint(Canvas canvas, Size size) {
    if (samples.length < 2) return;
    double maxV = 1.0;
    for (final v in samples) {
      if (v > maxV) maxV = v;
    }
    maxV *= 1.18;

    final path = Path();
    final fillPath = Path();
    final dx = size.width / (samples.length - 1);

    for (int i = 0; i < samples.length; i++) {
      final x = i * dx;
      final norm = (samples[i] / maxV).clamp(0.0, 1.0);
      final y = size.height - (norm * (size.height - 8)) - 4;
      if (i == 0) {
        path.moveTo(x, y);
        fillPath.moveTo(x, size.height);
        fillPath.lineTo(x, y);
      } else {
        final prevX = (i - 1) * dx;
        final prevNorm = (samples[i - 1] / maxV).clamp(0.0, 1.0);
        final prevY = size.height - (prevNorm * (size.height - 8)) - 4;
        final cx = (prevX + x) / 2;
        path.cubicTo(cx, prevY, cx, y, x, y);
        fillPath.cubicTo(cx, prevY, cx, y, x, y);
      }
    }

    fillPath.lineTo(size.width, size.height);
    fillPath.close();

    final fillPaint = Paint()
      ..shader = const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [Color(0x55D4AF37), Color(0x00D4AF37)],
      ).createShader(Rect.fromLTWH(0, 0, size.width, size.height));
    canvas.drawPath(fillPath, fillPaint);

    final linePaint = Paint()
      ..color = NovaColors.goldLight
      ..strokeWidth = 2.2
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;
    canvas.drawPath(path, linePaint);
  }

  @override
  bool shouldRepaint(covariant _LiveWavePainter oldDelegate) => true;
}
