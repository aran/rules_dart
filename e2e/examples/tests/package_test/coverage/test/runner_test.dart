import 'package:shapes/shapes.dart';
import 'package:test/test.dart';

void main() {
  test('perimeter', () {
    expect(perimeter(2, 3), equals(10));
  });
  test('longer', () {
    expect(longer(3, 2), equals(3));
  });
}
