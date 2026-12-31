/// Versioned runtime recorded by the host when publishing an application.
enum ApplicationRuntime {
  html('html', '.html'),
  react18('react-18.3.1', '.jsx'),
  three180('three-0.180.0', '.html'),
  reactThree180('react-18.3.1+three-0.180.0', '.jsx');

  const ApplicationRuntime(this.wireValue, this.extension);

  /// Stable identifier in a saved create_application result.
  final String wireValue;

  /// Extension of the editable application source file.
  final String extension;

  /// Whether this runtime compiles JSX via the offline React compiler.
  bool get usesReact => this == react18 || this == reactThree180;

  /// Whether this runtime loads the offline Three.js engine.
  bool get usesThree => this == three180 || this == reactThree180;

  /// Older saved applications have no runtime field and contain HTML.
  static ApplicationRuntime? fromSaved(Object? value) {
    if (value == null) return html;
    return values.where((runtime) => runtime.wireValue == value).firstOrNull;
  }
}
