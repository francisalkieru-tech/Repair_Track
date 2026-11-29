/// Hides personal details on pages that anyone with a link can open.
///
/// A tracking link is sent by SMS and can be forwarded, so the person who
/// opens it only sees the full name, number and address when they are the
/// customer who made the request (signed in as that customer).
class Privacy {
  /// "Juan Dela Cruz" -> "Juan C."
  static String maskName(String name) {
    final parts =
        name.trim().split(RegExp(r'\s+')).where((p) => p.isNotEmpty).toList();
    if (parts.isEmpty) return '';
    if (parts.length == 1) return '${parts.first[0]}•••';
    return '${parts.first} ${parts.last[0].toUpperCase()}.';
  }

  /// "09171234567" -> "09••••••567"
  static String maskPhone(String phone) {
    final digits = phone.replaceAll(RegExp(r'\s+'), '');
    if (digits.length <= 5) return '•' * digits.length;
    return digits.substring(0, 2) +
        '•' * (digits.length - 5) +
        digits.substring(digits.length - 3);
  }

  /// "Blk 5, Rizal St., Brgy. Sto. Domingo, Virac, Catanduanes"
  ///   -> "•••, Brgy. Sto. Domingo, Virac, Catanduanes"
  /// (house/block and street are hidden)
  static String maskAddress(String address) {
    final parts = address
        .split(',')
        .map((p) => p.trim())
        .where((p) => p.isNotEmpty)
        .toList();
    if (parts.isEmpty) return '';
    if (parts.length >= 3) return '•••, ${parts.sublist(2).join(', ')}';
    if (parts.length == 2) return '•••, ${parts.last}';
    return '•••';
  }
}
