import 'package:flutter_test/flutter_test.dart';
import 'package:rift/features/home/host_card.dart';

void main() {
  test('the degrees decide, whatever the system says', () {
    String at(num c) => tempLevel(c, 'nominal').$1;
    expect([at(40), at(74.4), at(74.6), at(84.4), at(85), at(95)], ['Normal', 'Normal', 'Warm', 'Warm', 'Hot', 'Hot']);
    expect(tempLevel(95, 'nominal').$2, TempTone.hot);
    expect(tempLevel(60, 'fair').$1, 'Normal');
  });

  test('without degrees, the system\'s own state', () {
    expect([for (final s in [null, 'nominal', 'fair', 'serious', 'critical']) tempLevel(null, s).$1], ['Normal', 'Normal', 'Warm', 'Hot', 'Critical']);
  });
}
