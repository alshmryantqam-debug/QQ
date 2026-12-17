class ApiResult { const ApiResult({required this.ok,this.rows=const [],this.error}); final bool ok; final List<Map<String,String>> rows; final String? error; }
