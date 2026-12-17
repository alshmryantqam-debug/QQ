import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'api_result.dart';
class MikrotikClient {
 MikrotikClient({required this.host,required this.username,required this.password,this.port=8728});
 final String host,username,password; final int port;
 Socket? _socket; StreamSubscription<List<int>>? _sub; final List<int> _buffer=[]; final List<List<String>> _packets=[];
 Completer<List<List<String>>>? _waiter; Future<void> _serial=Future.value(); bool _logged=false,_dead=true;
 Future<void> connect() async {
  if(!_dead&&_socket!=null)return;
  _dead=false; _buffer.clear(); _socket=await Socket.connect(host,port,timeout:const Duration(seconds:8));
  _sub=_socket!.listen(_receive,onError:(e)=>_drop(),onDone:_drop,cancelOnError:true);
  final response=await _exchange(['/login','=name='+username,'=password='+password],const Duration(seconds:8));
  if(response.expand((e)=>e).any((e)=>e.startsWith('=ret='))){
   final ret=response.expand((e)=>e).firstWhere((e)=>e.startsWith('=ret=')).substring(5);
   final digest=md5.convert([0,...utf8.encode(password),...hex.decode(ret)]).toString();
   final legacy=await _exchange(['/login','=name='+username,'=response=00'+digest],const Duration(seconds:8));
   if(_error(legacy)!=null)throw Exception(_error(legacy));
  } else if(_error(response)!=null) throw Exception(_error(response));
  _logged=true;
 }
 Future<ApiResult> command(String path,[Map<String,String>? params,Duration? timeout]){
  final c=Completer<ApiResult>();
  _serial=_serial.then((_) async {try{
   if(!_logged||_dead)await connect();
   final words=<String>[path]; params?.forEach((k,v)=>words.add('='+k+'='+v));
   final reply=await _exchange(words,timeout??const Duration(seconds:12));
   final rows=<Map<String,String>>[];
   for(final packet in reply){if(packet.isNotEmpty&&packet.first=='!re'){final row=<String,String>{};for(final w in packet.skip(1)){if(w.startsWith('=')){final i=w.indexOf('=',1);if(i>0)row[w.substring(1,i)]=w.substring(i+1);}}rows.add(row);}}
   c.complete(ApiResult(ok:_error(reply)==null,rows:rows,error:_error(reply)));
  }catch(e){_drop();c.complete(ApiResult(ok:false,error:e.toString().replaceFirst('Exception: ','')));}});
  return c.future;
 }
 Future<List<List<String>>> _exchange(List<String> words,Duration timeout) async {
  if(_socket==null||_dead)throw const SocketException('Not connected');
  if(_waiter!=null)throw StateError('Only one RouterOS request is allowed at a time');
  final c=Completer<List<List<String>>>();_waiter=c;
  try{_socket!.add(encodeSentence(words));await _socket!.flush();return await c.future.timeout(timeout,onTimeout:()=>throw TimeoutException('انتهت مهلة استجابة الراوتر'));}
  finally{if(identical(_waiter,c))_waiter=null;}
 }
 void _receive(List<int> data){
  _buffer.addAll(data);
  while(_buffer.isNotEmpty){
   final words=<String>[];var pos=0;var ended=false;
   while(pos<_buffer.length){
    final decoded=_length(_buffer,pos);if(decoded==null)break;
    final n=decoded.$1,head=decoded.$2;pos+=head;
    if(n==0){ended=true;break;}
    if(_buffer.length-pos<n){pos-=head;break;}
    words.add(utf8.decode(_buffer.sublist(pos,pos+n),allowMalformed:true));pos+=n;
   }
   if(!ended)break;
   _buffer.removeRange(0,pos);_packets.add(words);
   if(words.firstOrNull=='!done'||words.firstOrNull=='!trap'||words.firstOrNull=='!fatal'){
    final c=_waiter;if(c!=null&&!c.isCompleted){final result=List<List<String>>.from(_packets);_packets.clear();c.complete(result);}
   }
  }
 }
 static List<int> encodeSentence(List<String> words){final out=<int>[];for(final w in words){final b=utf8.encode(w);out.addAll(_encodeLength(b.length));out.addAll(b);}out.add(0);return out;}
 static List<int> _encodeLength(int n){if(n<0x80)return[n];if(n<0x4000)return[(n>>8)|0x80,n&255];if(n<0x200000)return[(n>>16)|0xC0,(n>>8)&255,n&255];if(n<0x10000000)return[(n>>24)|0xE0,(n>>16)&255,(n>>8)&255,n&255];return[0xF0,(n>>24)&255,(n>>16)&255,(n>>8)&255,n&255];}
 static (int,int)? _length(List<int>b,int i){if(i>=b.length)return null;final a=b[i];if(a<128)return(a,1);if(a<192)return i+1<b.length?(((a&63)<<8)|b[i+1],2):null;if(a<224)return i+2<b.length?(((a&31)<<16)|(b[i+1]<<8)|b[i+2],3):null;if(a<240)return i+3<b.length?(((a&15)<<24)|(b[i+1]<<16)|(b[i+2]<<8)|b[i+3],4):null;if(a==240)return i+4<b.length?((b[i+1]<<24)|(b[i+2]<<16)|(b[i+3]<<8)|b[i+4],5):null;throw const FormatException('Invalid RouterOS length');}
 static String? _error(List<List<String>> packets){for(final p in packets){if(p.isNotEmpty&&(p.first=='!trap'||p.first=='!fatal')){for(final w in p){if(w.startsWith('=message='))return w.substring(9);}return 'رفض الراوتر تنفيذ الأمر';}}return null;}
 void _drop(){_dead=true;_logged=false;_socket?.destroy();_socket=null;_sub?.cancel();_sub=null;final c=_waiter;if(c!=null&&!c.isCompleted)c.completeError(const SocketException('Connection closed'));}
 Future<void> close() async {_drop();await _sub?.cancel();}
}
