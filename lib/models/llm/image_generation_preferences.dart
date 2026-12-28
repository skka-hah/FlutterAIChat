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
