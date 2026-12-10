import 'package:flutter_test/flutter_test.dart';
import 'package:purlnote/data/outbox.dart';
import 'package:purlnote/ravelry/models.dart';
import 'package:purlnote/screens/project_gear.dart';

void main() {
  test('needle sizes are kept whole on the phone but sent to Ravelry as IDs', () {
    final changes = {
      'needle_sizes': [
        {'id': 7, 'name': 'US 6 - 4.0 mm'},
        {'id': 5, 'name': 'US 4 - 3.5 mm'},
      ],
      'progress': 40,
    };
    expect(toRavelry(changes), {
      'needle_sizes': [5, 7],
      'progress': 40,
    });
  });

  test('the same needles in another order or shape are not a conflict', () {
    final fromRavelry = [
      {'id': 5, 'name': 'US 4 - 3.5 mm', 'metric': 3.5},
      {'id': 7, 'name': 'US 6 - 4.0 mm', 'metric': 4},
    ];
    final mine = [
      {'id': 7, 'name': 'US 6 - 4.0 mm'},
      {'id': 5, 'name': 'US 4 - 3.5 mm'},
    ];
    expect(sameValue(comparable('needle_sizes', fromRavelry), comparable('needle_sizes', mine)), isTrue);
    expect(sameValue(comparable('needle_sizes', fromRavelry), comparable('needle_sizes', [mine.first])), isFalse);
  });

  test('a needle size reads Ravelry\'s name, or is built from its parts', () {
    expect(NeedleSize.fromJson({'id': 3, 'name': 'US 6 - 4.0 mm', 'metric': 4})!.id, 3);
    expect(NeedleSize.fromJson({'metric': 4, 'us': '6'})!.name, 'US 6 - 4.0 mm');
    expect(NeedleSize.fromJson({'metric': 2.75})!.name, '2.75 mm');
    expect(NeedleSize.fromJson(const {}), isNull);
    expect(const NeedleSize(id: 3, name: 'a'), const NeedleSize(id: 3, name: 'b'));
  });

  test('a project\'s yarn keeps the IDs needed to change or remove it', () {
    final project = Project.fromJson({
      'id': 1,
      'name': 'Ava Jacket',
      'packs': [
        {
          'id': 90,
          'stash_id': 12,
          'yarn': {'id': 44, 'name': 'Tynn Merinoull', 'yarn_company_name': 'Sandnes Garn'},
          'skeins': '3',
        },
      ],
    });
    final yarn = project.yarns.single;
    expect(yarn.packId, 90);
    expect(yarn.stashId, 12);
    expect(yarn.yarnId, 44);
    expect(yarn.skeins, 3, reason: 'Ravelry sometimes sends numbers as text');
  });

  test('a picked yarn is named with its brand, once', () {
    const stash = StashYarn(id: 1, name: 'Air', companyName: 'Drops', colorway: 'Beige mix');
    expect(const YarnPick.stash(stash).title, 'Drops Air');
    expect(const YarnPick.stash(stash).subtitle, 'From your stash · Beige mix');
    const result = YarnResult(id: 2, name: 'Sandnes Garn Tynn Merinoull', company: 'Sandnes Garn');
    expect(const YarnPick.ravelry(result).title, 'Sandnes Garn Tynn Merinoull');
    expect(const YarnPick.named('Mystery wool').title, 'Mystery wool');
  });
}
