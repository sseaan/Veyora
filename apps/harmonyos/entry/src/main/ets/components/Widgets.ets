import { Game, portraitCoverURL, heroCoverURL } from '../domain/Models';
import { statusLabel } from '../domain/Models';
import { formatCompactPlaytime, formatRating } from '../domain/Time';
import {
  ACCENT, CARD_BG, STAR_COLOR, TEXT_PRIMARY, TEXT_SECONDARY, TEXT_TERTIARY, cardShadow,
  coverColors, statusBackground, statusColor
} from '../common/Theme';

@Component
export struct StatusTag {
  @Prop status: string = 'backlog';
  @Prop compact: boolean = false;

  build() {
    Text(statusLabel(this.status))
      .fontSize(this.compact ? 10 : 11)
      .fontWeight(FontWeight.Medium)
      .fontColor(statusColor(this.status))
      .backgroundColor(statusBackground(this.status))
      .borderRadius(this.compact ? 8 : 10)
      .padding({
        left: this.compact ? 6 : 8,
        right: this.compact ? 6 : 8,
        top: this.compact ? 2 : 3,
        bottom: this.compact ? 2 : 3
      })
  }
}

@Component
export struct StarRow {
  @Prop rating: number | null = null;
  @Prop starSize: number = 12;

  build() {
    Row({ space: 1 }) {
      ForEach([0, 1, 2, 3, 4], (index: number) => {
        Text(this.starFor(index))
          .fontSize(this.starSize)
          .fontColor(STAR_COLOR)
      })
    }
  }

  private starFor(index: number): string {
    if (this.rating === null) {
      return '☆';
    }
    const stars: number = this.rating / 2;
    if (stars >= index + 1) {
      return '★';
    }
    if (stars >= index + 0.5) {
      return '⯪';
    }
    return '☆';
  }
}

@Component
export struct CoverImage {
  @Prop title: string = '';
  @Prop url: string | null = null;
  @Prop coverWidth: number = 44;
  @Prop coverHeight: number = 58;
  @Prop radius: number = 8;

  build() {
    Stack() {
      Text(this.initials())
        .fontSize(this.coverWidth * 0.34)
        .fontWeight(FontWeight.Bold)
        .fontColor('#FFFFFF')
      if (this.url !== null && this.url.length > 0) {
        Image(this.url)
          .width('100%')
          .height('100%')
          .objectFit(ImageFit.Cover)
          .borderRadius(this.radius)
      }
    }
    .width(this.coverWidth)
    .height(this.coverHeight)
    .borderRadius(this.radius)
    .clip(true)
    .linearGradient({
      angle: 135,
      colors: coverColors(this.title)
    })
  }

  private initials(): string {
    const words: string[] = this.title.trim().split(' ');
    let result: string = '';
    for (let i = 0; i < words.length && result.length < 2; i++) {
      if (words[i].length > 0) {
        result += words[i].charAt(0).toUpperCase();
      }
    }
    return result.length === 0 ? '?' : result;
  }
}

@Component
export struct GameRowView {
  @Prop game: Game;
  @Prop totalSeconds: number = 0;
  @Prop lastPlayed: string = '';

  build() {
    Row({ space: 12 }) {
      CoverImage({ title: this.game.title, url: this.game.coverURL, coverWidth: 46, coverHeight: 60 })

      Column({ space: 4 }) {
        Text(this.game.title)
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor(TEXT_PRIMARY)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Row({ space: 6 }) {
          StatusTag({ status: this.game.status, compact: true })
          if (this.game.platformNames.length > 0) {
            Text(this.game.platformNames.join(' · '))
              .fontSize(11)
              .fontColor(TEXT_TERTIARY)
              .maxLines(1)
          }
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      Column({ space: 5 }) {
        Text(formatCompactPlaytime(this.totalSeconds))
          .fontSize(12)
          .fontWeight(FontWeight.Medium)
          .fontColor(TEXT_SECONDARY)
        StarRow({ rating: this.game.rating, starSize: 10 })
        if (this.lastPlayed.length > 0) {
          Text(this.lastPlayed)
            .fontSize(10)
            .fontColor(TEXT_TERTIARY)
        }
      }
      .alignItems(HorizontalAlign.End)
    }
    .width('100%')
    .padding({ left: 12, right: 12, top: 11, bottom: 11 })
    .backgroundColor(CARD_BG)
    .borderRadius(18)
    .shadow(cardShadow())
  }
}


/** Library list row: blurred cover backdrop with a sharp mini cover and info. */
@Component
export struct GameHeroRow {
  @Prop game: Game;
  @Prop totalSeconds: number = 0;
  @Prop lastPlayed: string = '';

  build() {
    Stack({ alignContent: Alignment.BottomStart }) {
      if (heroCoverURL(this.game) !== null) {
        Image(heroCoverURL(this.game))
          .width('100%')
          .height(108)
          .objectFit(ImageFit.Cover)
      } else {
        Column()
          .width('100%')
          .height(108)
          .linearGradient({ angle: 135, colors: coverColors(this.game.title) })
      }

      Column()
        .width('100%')
        .height(108)
        .linearGradient({
          direction: GradientDirection.Bottom,
          colors: [['#4D000000', 0.0], ['#A6000000', 0.55], ['#D9000000', 1.0]]
        })

      Row({ space: 10 }) {
        CoverImage({ title: this.game.title, url: portraitCoverURL(this.game), coverWidth: 42, coverHeight: 56, radius: 8 })

        Column({ space: 4 }) {
          Text(this.game.title)
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .fontColor('#FFFFFF')
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Row({ space: 6 }) {
            StatusTag({ status: this.game.status, compact: true })
            Text(this.game.platformNames.join(' · '))
              .fontSize(10)
              .fontColor('#CCFFFFFF')
              .maxLines(1)
          }
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        Column({ space: 3 }) {
          Text(formatCompactPlaytime(this.totalSeconds))
            .fontSize(12)
            .fontWeight(FontWeight.Medium)
            .fontColor('#FFFFFF')
          StarRow({ rating: this.game.rating, starSize: 9 })
          if (this.lastPlayed.length > 0) {
            Text(this.lastPlayed)
              .fontSize(9)
              .fontColor('#B3FFFFFF')
          }
        }
        .alignItems(HorizontalAlign.End)
      }
      .width('100%')
      .padding(12)
      .alignItems(VerticalAlign.Bottom)
    }
    .width('100%')
    .height(108)
    .borderRadius(18)
    .clip(true)
    .shadow(cardShadow())
  }
}

/** Library card: cover fills the card, info sits over a bottom scrim. */
@Component
export struct GameCoverCard {
  @Prop game: Game;
  @Prop totalSeconds: number = 0;
  @Prop compact: boolean = false;

  build() {
    Stack({ alignContent: Alignment.BottomStart }) {
      if (portraitCoverURL(this.game) !== null) {
        Image(portraitCoverURL(this.game))
          .width('100%')
          .height('100%')
          .objectFit(ImageFit.Cover)
      } else {
        Column()
          .width('100%')
          .height('100%')
          .linearGradient({ angle: 135, colors: coverColors(this.game.title) })
      }

      Column()
        .width('100%')
        .height('100%')
        .linearGradient({
          direction: GradientDirection.Bottom,
          colors: [['#00000000', 0.25], ['#73000000', 0.62], ['#E6000000', 1.0]]
        })

      Column({ space: 4 }) {
        Text(this.game.title)
          .fontSize(this.compact ? 12 : 14)
          .fontWeight(FontWeight.Medium)
          .fontColor('#FFFFFF')
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Row({ space: 5 }) {
          StatusTag({ status: this.game.status, compact: true })
          Text(formatCompactPlaytime(this.totalSeconds))
            .fontSize(this.compact ? 9 : 10)
            .fontColor('#D9FFFFFF')
        }
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .padding(this.compact ? 8 : 10)
    }
    .width('100%')
    .aspectRatio(2.0 / 3.0)
    .borderRadius(this.compact ? 14 : 18)
    .clip(true)
    .shadow(cardShadow())
  }
}

@Component
export struct StatTile {
  @Prop label: string = '';
  @Prop value: string = '';
  @Prop detail: string = '';

  build() {
    Column({ space: 5 }) {
      Text(this.label)
        .fontSize(10)
        .fontColor(TEXT_TERTIARY)
      Text(this.value)
        .fontSize(16)
        .fontWeight(FontWeight.Bold)
        .fontColor(TEXT_PRIMARY)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      if (this.detail.length > 0) {
        Text(this.detail)
          .fontSize(9)
          .fontColor(TEXT_TERTIARY)
          .maxLines(2)
      }
    }
    .alignItems(HorizontalAlign.Start)
    .layoutWeight(1)
    .padding(14)
    .backgroundColor(CARD_BG)
    .borderRadius(16)
    .shadow(cardShadow())
  }
}

@Component
export struct SectionCard {
  @Prop title: string = '';
  @BuilderParam content: () => void;

  build() {
    Column({ space: 12 }) {
      if (this.title.length > 0) {
        Text(this.title.toUpperCase())
          .fontSize(11)
          .fontWeight(FontWeight.Bold)
          .fontColor(TEXT_TERTIARY)
          .letterSpacing(1)
      }
      this.content()
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(16)
    .backgroundColor(CARD_BG)
    .borderRadius(20)
    .shadow(cardShadow())
  }
}

@Component
export struct EmptyHint {
  @Prop title: string = '';
  @Prop detail: string = '';
  @Prop actionLabel: string = '';
  onAction: () => void = () => {};

  build() {
    Column({ space: 10 }) {
      Text(this.title)
        .fontSize(16)
        .fontWeight(FontWeight.Medium)
        .fontColor(TEXT_PRIMARY)
      Text(this.detail)
        .fontSize(12)
        .fontColor(TEXT_SECONDARY)
        .textAlign(TextAlign.Center)
      if (this.actionLabel.length > 0) {
        Button(this.actionLabel)
          .fontSize(13)
          .backgroundColor(ACCENT)
          .fontColor('#FFFFFF')
          .height(36)
          .borderRadius(18)
          .onClick(() => this.onAction())
      }
    }
    .width('100%')
    .padding({ left: 32, right: 32, top: 48, bottom: 48 })
    .alignItems(HorizontalAlign.Center)
  }
}

export function ratingText(rating: number | null): string {
  return formatRating(rating);
}
