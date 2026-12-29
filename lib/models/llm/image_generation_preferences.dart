/// User defaults for a configured image model.
class ImageGenerationPreferences {
  const ImageGenerationPreferences({
    this.quality,
    this.size,
    this.format,
    this.background,
  });

  final String? quality;
  final String? size;
  final String? format;
  final String? background;

  /// A transparent background requires a format that can carry alpha.
  static bool allowsFormatAndBackground(String? format, String? background) =>
      format != 'jpeg' || background != 'transparent';

  factory ImageGenerationPreferences.fromJson(Map<String, dynamic> json) =>
      ImageGenerationPreferences(
        quality: json['quality'] as String?,
        size: json['size'] as String?,
        format: json['format'] as String?,
        background: json['background'] as String?,
      );

  Map<String, dynamic> toJson() => {
        if (quality != null) 'quality': quality,
        if (size != null) 'size': size,
        if (format != null) 'format': format,
        if (background != null) 'background': background,
      };
}
