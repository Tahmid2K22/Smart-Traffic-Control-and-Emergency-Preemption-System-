import 'package:flutter/material.dart';

import '../services/map_search_service.dart';

/// Displays live route traffic congestion status and delay minutes.
class TrafficStatusBadge extends StatelessWidget {
  const TrafficStatusBadge({
    super.key,
    required this.trafficLevel,
    this.delayMinutes = 0,
  });

  final TrafficLevel trafficLevel;
  final int delayMinutes;

  @override
  Widget build(BuildContext context) {
    if (trafficLevel == TrafficLevel.unknown) {
      return const SizedBox.shrink();
    }

    final (color, bgColor, icon) = switch (trafficLevel) {
      TrafficLevel.clear => (
        const Color(0xFF1B7F46),
        const Color(0xFFE9F7EF),
        Icons.check_circle_outline_rounded,
      ),
      TrafficLevel.moderate => (
        const Color(0xFFB45309),
        const Color(0xFFFEF3C7),
        Icons.traffic_rounded,
      ),
      TrafficLevel.heavy => (
        const Color(0xFFB91C1C),
        const Color(0xFFFEE2E2),
        Icons.warning_amber_rounded,
      ),
      TrafficLevel.unknown => (
        Colors.grey,
        Colors.grey.shade100,
        Icons.info_outline_rounded,
      ),
    };

    final text = delayMinutes > 0
        ? '${trafficLevel.label} (+$delayMinutes min)'
        : trafficLevel.label;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 15, color: color),
          const SizedBox(width: 6),
          Text(
            text,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: color,
            ),
          ),
        ],
      ),
    );
  }
}
