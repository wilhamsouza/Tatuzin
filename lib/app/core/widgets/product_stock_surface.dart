import 'package:flutter/material.dart';

/// Route wrapper retained while all modules inherit the shared app theme.
class ProductStockSurface extends StatelessWidget {
  const ProductStockSurface({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => child;
}
