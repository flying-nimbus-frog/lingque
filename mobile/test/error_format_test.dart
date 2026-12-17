import 'package:flutter_test/flutter_test.dart';
import 'package:lingque/api/protocol.dart';

void main() {
  test('OpenCode 错误对象提取可读文案', () {
    expect(formatOpencodeError({'message': '模型额度不足'}), '模型额度不足');
    expect(
        formatOpencodeError({
          'data': {'message': 'Provider error'}
        }),
        'Provider error');
    expect(formatOpencodeError('超时'), '超时');
    expect(formatOpencodeError(null), '执行出错');
  });
}
