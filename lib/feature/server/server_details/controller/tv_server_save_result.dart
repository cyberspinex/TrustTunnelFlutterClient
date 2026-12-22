import 'package:trusttunnel/common/error/model/presentation_field.dart';

enum TvServerSaveResult { saved, invalid, profileChanged, sessionChanged, missingRoutingProfile, failed }

typedef TvServerSaveOutcome = ({TvServerSaveResult result, List<PresentationField> fieldErrors});
