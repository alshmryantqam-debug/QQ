import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../core/mikrotik/mikrotik_client.dart';
import '../../core/utils/network_diagnostics.dart';
import '../../core/theme/nova_theme.dart';

class NetworkDoctorScreen extends StatefulWidget{
  const NetworkDoctorScreen({super.key});
  @override State<NetworkDoctorScreen> createState()=>_NetworkDoctorScreenState();
}
class _NetworkDoctorScreenState extends State<NetworkDoctorScreen>{
  bool _busy=false,_stop=false;int _stage=0,_cpu=-1,_ports=0,_ppp=0,_ping=0;
  final _titles=['موارد الراوتر','الواجهات والمنافذ','الكابلات والسرعة','العناوين والمسارات','DNS والإنترنت','خدمات DHCP','مشتركو PPPoE والطوابير','خدمة الهوتسبوت والبطاقات'];
  final _states=List<String>.filled(8,'waiting');final List<_Finding> _findings=[];
  int get _score => (100-_findings.where((x)=>x.level=='critical').length*25-_findings.where((x)=>x.level=='warning').length*10).clamp(0,100).toInt();
  Future<ApiResult> _read(String p,[Map<String,String>? a,int sec=12])=>MikroTikClient.instance.command(p,a,Duration(seconds:sec));
  void _add(String l,String t,String d,{String? actionLabel,Future<void> Function()? action}){if(mounted)setState(()=>_findings.add(_Finding(l,t,d,actionLabel:actionLabel,action:action)));}
  Future<void> _runStage(int i,Future<void> Function() fn)async{
    if(_stop||!mounted)return;
    setState((){_stage=i+1;_states[i]='running';});
    try{await fn();if(mounted)setState(()=>_states[i]='done');}
    catch(e){_add('warning',_titles[i],'تعذر إكمال الفحص: $e');if(mounted)setState(()=>_states[i]='warning');}
  }
  Future<void> _repairEmptyDns() async {
    final approved=await showDialog<bool>(context:context,builder:(ctx)=>AlertDialog(
      backgroundColor:NovaColors.surface,
      title:const Text('تأكيد إصلاح DNS',style:TextStyle(color:NovaColors.goldLight,fontWeight:FontWeight.w900)),
      content:const Text('سيتم تعيين خوادم DNS إلى 1.1.1.1 و 8.8.8.8 لأن قائمة DNS الحالية فارغة. لن يتم تغيير allow-remote-requests أو أي إعداد آخر.',style:TextStyle(color:NovaColors.textSub,height:1.5)),
      actions:[TextButton(onPressed:()=>Navigator.pop(ctx,false),child:const Text('إلغاء')),FilledButton(onPressed:()=>Navigator.pop(ctx,true),child:const Text('تأكيد الإصلاح'))],
    ));
    if(approved!=true||!mounted)return;
    final result=await _read('/ip/dns/set',{'servers':'1.1.1.1,8.8.8.8'},15);
    if(!mounted)return;
    if(!result.ok){showNovaToast(context,'فشل إصلاح DNS: '+result.error,error:true);return;}
    final verify=await _read('/ip/dns/print',null,12);
    if(!mounted)return;
    final actual=verify.ok&&verify.rows.isNotEmpty?(verify.rows.first['servers']??''):'';
    if(actual.contains('1.1.1.1')&&actual.contains('8.8.8.8')){
      setState(()=>_findings.removeWhere((x)=>x.title=='خوادم DNS'&&x.level=='warning'));
      _add('ok','تم إصلاح DNS والتحقق منه',actual);
      showNovaToast(context,'تم إصلاح DNS والتحقق من الإعداد');
    }else{
      showNovaToast(context,'تم إرسال الأمر لكن التحقق لم يثبت تطبيق الإعداد؛ أعد الفحص.',error:true);
    }
  }
  Future<void> _scan()async{
    if(_busy)return;
    setState((){_busy=true;_stop=false;_stage=0;_findings.clear();_cpu=-1;_ports=0;_ppp=0;_ping=0;for(var i=0;i<8;i++)_states[i]='waiting';});
    await _runStage(0,()async{
      final r=await _read('/system/resource/print'),id=await _read('/system/identity/print');if(!r.ok)throw r.error;
      final x=r.rows.isEmpty?<String,String>{}:r.rows.first;_cpu=int.tryParse(x['cpu-load']??'')??-1;
      if(_cpu>=85)_add('critical','ضغط CPU مرتفع','استخدام المعالج $_cpu%');
      else _add('ok','موارد الراوتر','CPU: ${_cpu<0?'غير متاح':'$_cpu%'} • RAM الحرة: ${x['free-memory']??'غير متاحة'}');
      if(id.ok&&id.rows.isNotEmpty)_add('info','هوية الراوتر',id.rows.first['name']??'تمت القراءة');
    });
    if(!_stop)await _runStage(1,()async{
      final r=await _read('/interface/print',{'.proplist':'.id,name,type,running,disabled,mtu,mac-address'});if(!r.ok)throw r.error;
      _ports=r.rows.length;final down=r.rows.where((x)=>x['disabled']!='true'&&x['running']!='true').length;
      _add(down>0?'warning':'ok','الواجهات','عدد الواجهات: $_ports • غير العاملة: $down');
    });
    if(!_stop)await _runStage(2,()async{
      final list=await _read('/interface/ethernet/print',{'.proplist':'.id,name,disabled'});
      if(!list.ok){_add('info','فحص Ethernet غير متاح',list.error);return;}
      final ports=list.rows.where((x)=>x['disabled']!='true').take(10);
      var bad=0, checked=0, failed=0;
      for(final p in ports){
        if(_stop)break;
        final name=p['name']??'';
        if(name.isEmpty)continue;
        final m=await _read('/interface/ethernet/monitor',{'numbers':name,'once':''},7);
        if(!m.ok || m.rows.isEmpty){failed++;continue;}
        checked++;
        final x=m.rows.first;
        final status=(x['status']??'').toLowerCase(),rate=(x['rate']??'').toLowerCase();
        if((status.isNotEmpty&&status!='link-ok')||rate.contains('10mbps')||x['full-duplex']=='false'){
          bad++;
          _add('warning','ملاحظة على $name','${x['status']??'غير معروف'} • ${x['rate']??'سرعة غير معروفة'} • Full duplex: ${x['full-duplex']??'—'}');
        }
      }
      if(bad==0 && failed==0 && checked>0){
        _add('ok','منافذ Ethernet','لم تظهر علامات 10Mbps أو Half-Duplex في المنافذ المفحوصة ($checked).');
      } else if(failed>0){
        _add('info','فحص Ethernet غير مكتمل','تم فحص $checked منفذاً، وتعذر فحص $failed؛ لا يمكن اعتبار المنافذ غير المفحوصة سليمة.');
      } else if(checked==0){
        _add('info','لا توجد عينات Ethernet قابلة للفحص','لم تتوفر منافذ مفعّلة أو بيانات مراقبة.');
      }
    });
    if(!_stop)await _runStage(3,()async{
      final a=await _read('/ip/address/print',{'.proplist':'address,interface,disabled,invalid'});
      final r=await _read('/ip/route/print',{'.proplist':'dst-address,gateway,immediate-gw,active,flags'});
      if(!a.ok)throw a.error;if(!r.ok)throw r.error;
      final route=r.rows.any((x)=>(x['dst-address']=='0.0.0.0/0'||x['dst-address']=='0.0.0.0')&&(x['active']=='true'||(x['flags']??'').contains('A')));
      final valid=a.rows.where((x)=>x['disabled']!='true'&&x['invalid']!='true').length;
      _add(route?'ok':'critical',route?'المسار الافتراضي نشط':'لا يوجد مسار افتراضي نشط','عناوين صالحة: $valid • مسارات: ${r.rows.length}');
    });
    if(!_stop)await _runStage(4,()async{
      final d=await _read('/ip/dns/print'),p=await _read('/ping',{'address':'8.8.8.8','count':'3'},18);
      if(d.ok&&d.rows.isNotEmpty){final dns=d.rows.first['servers']??'';if(dns.trim().isEmpty){_add('warning','خوادم DNS','قائمة DNS فارغة؛ قد يمنع ذلك فتح المواقع بالأسماء. يمكن تعيين DNS عام بعد موافقتك.',actionLabel:'إصلاح DNS الآن',action:_repairEmptyDns);}else{_add('ok','خوادم DNS',dns);}}
      else _add('info','قراءة DNS',d.error.isEmpty?'لا توجد بيانات DNS':d.error);
      final ping = assessRouterPing(p);
      _ping = ping.successes;
      switch (ping.state) {
        case PingEvidenceState.reachable:
          _add('ok', 'الإنترنت يستجيب', 'الردود الناجحة: ${ping.successes} من ${ping.total}');
          break;
        case PingEvidenceState.unreachable:
          _add('critical', 'فشل الوصول إلى 8.8.8.8', 'اكتمل الاختبار دون أي رد ناجح (${ping.total} محاولات).');
          break;
        case PingEvidenceState.partial:
          _add('warning', 'استجابة متقطعة للإنترنت', 'الردود الناجحة: ${ping.successes} من ${ping.total}');
          break;
        case PingEvidenceState.unavailable:
          _add('info', 'تعذر اختبار الإنترنت', 'فشل أمر Ping: ${ping.message}');
          break;
        case PingEvidenceState.unknown:
          _add('info', 'نتيجة Ping غير حاسمة', 'لم يرجع الراوتر عينات كافية لإثبات نجاح الاتصال أو فشله.');
          break;
      }
    });
    if(!_stop)await _runStage(5,()async{
      final s=await _read('/ip/dhcp-server/print',{'.proplist':'name,interface,disabled,invalid'});
      if(!s.ok){_add('info','DHCP غير متاح',s.error);return;}
      final n=s.rows.where((x)=>x['disabled']!='true'&&x['invalid']!='true').length;
      final l=await _read('/ip/dhcp-server/lease/print',{'.proplist':'address,status,server'},12);
      _add('info','خدمات DHCP','خوادم فعالة: $n • عقود مقروءة: ${l.ok?l.rows.length:'غير متاح'}');
    });
    if(!_stop)await _runStage(6,()async{
      final a=await _read('/ppp/active/print',{'.proplist':'name,address,uptime,service'},18);
      final q=await _read('/queue/simple/print',{'.proplist':'name,disabled,max-limit'},15);
      if(a.ok)_ppp=a.rows.length;_add(a.ok?'ok':'info','مشتركو PPP',a.ok?'المتصلون الآن: $_ppp':a.error);
      _add(q.ok?'info':'warning','Simple Queue',q.ok?'القواعد المقروءة: ${q.rows.length}':q.error);
    });
    if(!_stop)await _runStage(7,()async{
      final servers=await _read('/ip/hotspot/print',{'.proplist':'name,interface,profile,disabled,invalid'},15);
      final users=await _read('/ip/hotspot/user/print',{'.proplist':'name,profile,disabled,limit-bytes-total,bytes-in,bytes-out'},18);
      final active=await _read('/ip/hotspot/active/print',{'.proplist':'user,address,mac-address'},15);
      if(!servers.ok)_add('info','قراءة خوادم Hotspot غير متاحة',servers.error);
      else {final enabled=servers.rows.where((x)=>x['disabled']!='true'&&x['invalid']!='true').length;
        if(enabled==0)_add('critical','لا يوجد Hotspot Server فعّال','لم يُعثر على خادم هوتسبوت مفعّل وصالح.');
        else _add('ok','خوادم Hotspot','الخوادم الفعّالة: '+enabled.toString());}
      if(!users.ok)_add('info','تعذر قراءة بطاقات Hotspot',users.error);
      else {final disabled=users.rows.where((x)=>x['disabled']=='true').length;final dup=<String,int>{};
        for(final row in users.rows){final n=(row['name']??'').trim().toLowerCase();if(n.isNotEmpty)dup[n]=(dup[n]??0)+1;}
        final duplicates=dup.values.where((v)=>v>1).length;
        _add('info','حسابات Hotspot','الإجمالي: '+users.rows.length.toString()+' • المعطّلة: '+disabled.toString());
        if(duplicates>0)_add('warning','أسماء بطاقات مكررة','عدد الأسماء المكررة: '+duplicates.toString());
        final exhausted=users.rows.where((x){final lim=int.tryParse(x['limit-bytes-total']??'')??0;final used=(int.tryParse(x['bytes-in']??'')??0)+(int.tryParse(x['bytes-out']??'')??0);return lim>0&&used>=lim;}).length;
        if(exhausted>0)_add('info','حد الاستهلاك','بطاقات وصلت للحد: '+exhausted.toString());}
      if(active.ok)_add('ok','جلسات Hotspot','المتصلون الآن: '+active.rows.length.toString());
      else _add('info','تعذر قراءة جلسات Hotspot',active.error);
    });
    if(mounted)setState((){_busy=false;if(_stop){for(var i=0;i<8;i++){if(_states[i]=='waiting'||_states[i]=='running')_states[i]='stopped';}}});
  }
  @override Widget build(BuildContext context){
    final critical=_findings.where((x)=>x.level=='critical').length,warnings=_findings.where((x)=>x.level=='warning').length;
    return Scaffold(backgroundColor:NovaColors.bg,appBar:AppBar(title:const Text('طبيب الشبكة',style:TextStyle(fontWeight:FontWeight.w900))),
      body:NovaScaffoldBg(child:ListView(padding:const EdgeInsets.all(14),children:[
        NovaCard(gradient:NovaColors.heroGradient,borderColor:NovaColors.borderGold,padding:const EdgeInsets.all(17),
          child:Column(crossAxisAlignment:CrossAxisAlignment.stretch,children:[
            const Row(children:[Icon(Icons.health_and_safety,color:NovaColors.goldLight,size:27),SizedBox(width:9),
              Text('فحص صحة الشبكة',style:TextStyle(color:NovaColors.goldLight,fontSize:17,fontWeight:FontWeight.w900))]),
            const SizedBox(height:8),const Text('سبع مراحل قراءة وتحليل. لا يغيّر الفحص إعدادات الراوتر ولا ينفّذ حظراً أو إصلاحاً تلقائياً.',
              style:TextStyle(color:NovaColors.muted,fontSize:12,height:1.5)),
            const SizedBox(height:15),Row(children:[Expanded(child:Text(_busy?'المرحلة $_stage من 8':_findings.isEmpty?'جاهز للفحص':'اكتمل الفحص',
              style:const TextStyle(color:NovaColors.text,fontWeight:FontWeight.w800))),
              Text('$_score / 100',style:const TextStyle(color:NovaColors.goldLight,fontSize:21,fontWeight:FontWeight.w900))]),
            const SizedBox(height:8),ClipRRect(borderRadius:BorderRadius.circular(99),child:LinearProgressIndicator(
              value:_busy?_stage/8:(_findings.isEmpty?0:1),minHeight:8,color:NovaColors.goldLight,backgroundColor:const Color(0x22FFFFFF))),
            const SizedBox(height:14),Row(children:[Expanded(child:ElevatedButton.icon(onPressed:_busy?null:_scan,
              icon:const Icon(Icons.radar),label:const Text('فحص الشبكة + الهوتسبوت'),style:ElevatedButton.styleFrom(backgroundColor:NovaColors.gold,
                foregroundColor:const Color(0xFF32105C),padding:const EdgeInsets.symmetric(vertical:13)))),
              if(_busy)Padding(padding:const EdgeInsets.only(left:8),child:OutlinedButton(onPressed:()=>setState(()=>_stop=true),child:const Text('إيقاف')))]),
          ])),
        const SizedBox(height:12),Row(children:[
          _metric('CPU',_cpu<0?'—':'$_cpu%',NovaColors.sky),const SizedBox(width:8),
          _metric('واجهات','$_ports',NovaColors.goldLight),const SizedBox(width:8),_metric('PPPoE','$_ppp',NovaColors.online)]),
        const SizedBox(height:16),const Text('مراحل التشخيص',style:TextStyle(color:NovaColors.goldLight,fontWeight:FontWeight.w900,fontSize:15)),
        const SizedBox(height:8),
        ...List.generate(8,(i){final st=_states[i],c=st=='done'?NovaColors.online:st=='warning'?NovaColors.gold:st=='running'?NovaColors.goldLight:NovaColors.muted;
          return Padding(padding:const EdgeInsets.only(bottom:7),child:NovaCard(padding:const EdgeInsets.all(12),child:Row(children:[
            Icon(st=='done'?Icons.check_circle:st=='warning'?Icons.warning_amber:Icons.circle_outlined,color:c),
            const SizedBox(width:10),Expanded(child:Text(_titles[i],style:const TextStyle(color:NovaColors.text,fontWeight:FontWeight.w800))),
            if(st=='running')const SizedBox(width:17,height:17,child:CircularProgressIndicator(strokeWidth:2,color:NovaColors.goldLight)),
          ])));}),
        if(_findings.isNotEmpty)...[
          const SizedBox(height:12),Row(children:[const Expanded(child:Text('نتائج الطبيب',style:TextStyle(color:NovaColors.goldLight,fontWeight:FontWeight.w900,fontSize:15))),
            Text('$critical حرج • $warnings تحذير',style:const TextStyle(color:NovaColors.muted,fontSize:11))]),const SizedBox(height:8),
          ..._findings.map((f)=>Padding(padding:const EdgeInsets.only(bottom:7),child:NovaCard(padding:const EdgeInsets.all(12),
            child:Row(crossAxisAlignment:CrossAxisAlignment.start,children:[
              Icon(f.level=='critical'?Icons.error:f.level=='warning'?Icons.warning_amber:f.level=='ok'?Icons.check_circle:Icons.info_outline,
                color:f.level=='critical'?NovaColors.offline:f.level=='warning'?NovaColors.gold:f.level=='ok'?NovaColors.online:NovaColors.sky),
              const SizedBox(width:9),Expanded(child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
                Text(f.title,style:const TextStyle(color:NovaColors.text,fontWeight:FontWeight.w900)),
                const SizedBox(height:3),Text(f.detail,style:const TextStyle(color:NovaColors.muted,fontSize:12,height:1.4)),
                if(f.action!=null&&f.actionLabel!=null)...[
                  const SizedBox(height:10),
                  Align(alignment:Alignment.centerRight,child:OutlinedButton.icon(
                    onPressed:_busy?null:f.action,
                    icon:const Icon(Icons.build_circle_outlined,size:17),
                    label:Text(f.actionLabel!),
                    style:OutlinedButton.styleFrom(foregroundColor:NovaColors.goldLight,side:const BorderSide(color:NovaColors.borderGold),visualDensity:VisualDensity.compact),
                  )),
                ],
              ])),
            ])))),
          TextButton.icon(onPressed:(){Clipboard.setData(ClipboardData(text:_findings.map((x)=>'[${x.level}] ${x.title}\n${x.detail}').join('\n\n')));
            showNovaToast(context,'تم نسخ تقرير الطبيب');},icon:const Icon(Icons.copy),label:const Text('نسخ التقرير')),
        ],
      ])));
  }
  Widget _metric(String t,String v,Color c)=>Expanded(child:NovaCard(padding:const EdgeInsets.all(10),
    child:Column(children:[Text(v,style:TextStyle(color:c,fontSize:19,fontWeight:FontWeight.w900)),
      Text(t,style:const TextStyle(color:NovaColors.muted,fontSize:10))])));
}
class _Finding{final String level,title,detail;final String? actionLabel;final Future<void> Function()? action;_Finding(this.level,this.title,this.detail,{this.actionLabel,this.action});}
