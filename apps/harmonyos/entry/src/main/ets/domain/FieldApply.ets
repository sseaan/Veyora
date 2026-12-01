import { Game, PlaySession } from './Models';
import { decodeBoolean, decodeNullableString, decodeNumber, decodeStringArray } from './Json';
import { CivilDate } from './CivilDate';

/** Applies one canonical JSON value to a typed field, used by conflict resolution. */
export function applyGameField(game: Game, field: string, text: string): void {
  const stringValue: string | null = decodeNullableString(text);
  switch (field) {
    case 'title':
      game.title = stringValue === null ? game.title : stringValue;
      break;
    case 'source':
      game.source = stringValue === null ? game.source : stringValue;
      break;
    case 'sourceGameId':
      game.sourceGameId = stringValue;
      break;
    case 'coverURL':
      game.coverURL = stringValue;
      break;
    case 'coverArtURL':
      game.coverArtURL = stringValue;
      break;
    case 'heroArtURL':
      game.heroArtURL = stringValue;
      break;
    case 'artworkAttribution':
      game.artworkAttribution = stringValue;
      break;
    case 'artworkSourceURL':
      game.artworkSourceURL = stringValue;
      break;
    case 'platformNames':
      game.platformNames = decodeStringArray(text);
      break;
    case 'status':
      game.status = stringValue === null ? game.status : stringValue;
      break;
    case 'rating':
      game.rating = decodeNumber(text);
      break;
    case 'tags':
      game.tags = decodeStringArray(text);
      break;
    case 'genres':
      game.genres = decodeStringArray(text);
      break;
    case 'releaseYear': {
      const year: number | null = decodeNumber(text);
      game.releaseYear = year === null ? null : Math.floor(year);
      break;
    }
    case 'startedAt':
      game.startedAt = stringValue;
      break;
    case 'completedAt':
      game.completedAt = stringValue;
      break;
    case 'notes':
      game.notes = stringValue;
      break;
    case 'importedPlaytimeSeconds': {
      const seconds: number | null = decodeNumber(text);
      game.importedPlaytimeSeconds = seconds === null ? 0 : Math.floor(seconds);
      break;
    }
    case 'deletedAt':
      game.deletedAt = stringValue;
      break;
    default:
      break;
  }
}

export function applySessionField(session: PlaySession, field: string, text: string): void {
  const stringValue: string | null = decodeNullableString(text);
  switch (field) {
    case 'gameId':
      session.gameId = stringValue === null ? session.gameId : stringValue;
      break;
    case 'playedOn':
      session.playedOn = stringValue === null ? session.playedOn : stringValue;
      break;
    case 'startedAt':
      session.startedAt = stringValue;
      break;
    case 'endedAt':
      session.endedAt = stringValue;
      break;
    case 'durationSeconds': {
      const seconds: number | null = decodeNumber(text);
      session.durationSeconds = seconds === null ? session.durationSeconds : Math.floor(seconds);
      break;
    }
    case 'platformName':
      session.platformName = stringValue;
      break;
    case 'note':
      session.note = stringValue;
      break;
    case 'deletedAt':
      session.deletedAt = stringValue;
      break;
    default:
      break;
  }
}

export function isValidCivilDate(value: string): boolean {
  return CivilDate.isValid(value);
}
