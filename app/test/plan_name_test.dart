import 'package:flutter_test/flutter_test.dart';
import 'package:rift/core/models.dart';

void main() {
  test('the plan name says Claude once, whatever Claude Code sends', () {
    expect(planName('pro'), 'Claude Pro');
    expect(planName('Claude Pro'), 'Claude Pro');
    expect(planName('claude max'), 'Claude Max');
    expect(planName('Claude'), 'Claude');
    expect(planName(''), 'Claude');
    expect(planName(null), 'Claude');
  });
}
