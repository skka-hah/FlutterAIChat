import 'expense_workbench_app.dart';
import 'neon_orbit_3d_game.dart';
import 'othello_worker_game.dart';

/// Complete, playable multi-file application fixture used for offline L5
/// compiler, execution, budget, and incremental-edit benchmarks.
class ComplexApplicationFixture {
  const ComplexApplicationFixture({
    required this.id,
    required this.title,
    required this.description,
    required this.runtime,
    required this.display,
    required this.orientation,
    required this.uses,
    required this.entrySource,
    required this.files,
    required this.editTargetModule,
    required this.editOldString,
    required this.editNewString,
    required this.maxCompiledBytes,
    required this.maxCompileMs,
  });

  final String id;
  final String title;
  final String description;
  final String runtime;
  final String display;
  final String orientation;
  final List<String> uses;
  final String entrySource;
  final Map<String, String> files;
  final String editTargetModule;
  final String editOldString;
  final String editNewString;
  final int maxCompiledBytes;
  final int maxCompileMs;

  /// Returns arguments formatted for `create_application`.
  Map<String, dynamic> toCreateArguments() => {
        'id': id,
        'title': title,
        'description': description,
        'runtime': runtime,
        'display': display,
        'orientation': orientation,
        'uses': uses,
        'files': files,
        'source': entrySource,
      };
}

/// All complex multi-file application benchmark fixtures.
const List<ComplexApplicationFixture> allComplexApplicationFixtures = [
  neonOrbit3dGameFixture,
  othelloWorkerGameFixture,
  expenseWorkbenchAppFixture,
];
