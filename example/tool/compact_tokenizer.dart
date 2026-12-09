import 'dart:convert';
import 'dart:io';

import 'package:semf_bench/compact_tokenizer.dart';

/// dart run tool/compact_tokenizer.dart TOKENIZER_JSON OUT
void main(List<String> args) {
  final json = jsonDecode(File(args[0]).readAsStringSync());
  final bytes = CompactTokenizer.write(json as Map<String, Object?>);
  File(args[1]).writeAsBytesSync(bytes);
  CompactTokenizer.read(File(args[1]).readAsBytesSync());
  stdout.writeln('${args[1]}: ${bytes.length} bytes');
}
