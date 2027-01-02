import 'package:flutter/material.dart';

/// Displays the live ARCore camera feed backed by a native Android texture.
class CameraPreviewWidget extends StatelessWidget {
  const CameraPreviewWidget({
    super.key,
    required this.textureId,
    required this.previewWidth,
    required this.previewHeight,
    required this.isTracking,
    this.compact = false,
    this.onTap,
    this.statusMessage,
  });

  final int? textureId;
  final double previewWidth;
  final double previewHeight;
  final bool isTracking;
  final bool compact;
  final VoidCallback? onTap;
  final String? statusMessage;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(compact ? 12 : 14);
    final child = ClipRRect(
      borderRadius: radius,
      child: Container(
        decoration: BoxDecoration(
          color: const Color(0xFF111827),
          borderRadius: radius,
          border: compact
              ? Border.all(color: Colors.white.withValues(alpha: 0.45), width: 1.5)
              : null,
        ),
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (textureId != null)
              FittedBox(
                fit: BoxFit.cover,
                clipBehavior: Clip.hardEdge,
                child: SizedBox(
                  width: previewWidth,
                  height: previewHeight,
                  child: Texture(textureId: textureId!),
                ),
              )
            else
              Center(
                child: Padding(
                  padding: const EdgeInsets.all(8),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.videocam_outlined,
                        color: const Color(0xFF94A3B8),
                        size: compact ? 22 : 28,
                      ),
                      if (!compact && statusMessage != null) ...[
                        const SizedBox(height: 6),
                        Text(
                          statusMessage!,
                          textAlign: TextAlign.center,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 11,
                            color: Color(0xFFCBD5E1),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            Positioned(
              left: 6,
              top: 6,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                decoration: BoxDecoration(
                  color: Colors.black54,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 6,
                      height: 6,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: isTracking
                            ? const Color(0xFF2CE5A0)
                            : (textureId != null
                                ? const Color(0xFFF5B800)
                                : const Color(0xFFEF4444)),
                      ),
                    ),
                    const SizedBox(width: 4),
                    Text(
                      compact ? 'Cam' : 'Camera • live',
                      style: const TextStyle(
                        fontSize: 9,
                        fontWeight: FontWeight.w700,
                        color: Colors.white,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            if (onTap != null)
              Positioned(
                right: 4,
                bottom: 4,
                child: Container(
                  padding: const EdgeInsets.all(3),
                  decoration: BoxDecoration(
                    color: Colors.black45,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Icon(
                    compact ? Icons.open_in_full : Icons.close_fullscreen,
                    size: 12,
                    color: Colors.white,
                  ),
                ),
              ),
          ],
        ),
      ),
    );

    if (onTap == null) return child;
    return GestureDetector(onTap: onTap, child: child);
  }
}
