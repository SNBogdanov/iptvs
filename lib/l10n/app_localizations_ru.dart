// ignore: unused_import
import 'package:intl/intl.dart' as intl;
import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for Russian (`ru`).
class AppLocalizationsRu extends AppLocalizations {
  AppLocalizationsRu([String locale = 'ru']) : super(locale);

  @override
  String get appTitle => 'IPTV Player';

  @override
  String get settingsTitle => 'Настройки';

  @override
  String get settingsLanguage => 'Язык';

  @override
  String get settingsLanguageSubtitle =>
      'Как в системе — или принудительно English / Русский. Применяется ко всему приложению сразу.';

  @override
  String get languageSystem => 'Система';

  @override
  String get languageEnglish => 'English';

  @override
  String get languageRussian => 'Русский';

  @override
  String get commonOn => 'Вкл';

  @override
  String get commonOff => 'Выкл';

  @override
  String get commonSave => 'Сохранить';

  @override
  String get commonCancel => 'Отмена';

  @override
  String get askProfileTitle => 'Спрашивать профиль при запуске';

  @override
  String get askProfileSubtitle =>
      'Выкл — сразу открывается последний использованный профиль. Профиль с PIN-кодом всё равно его спросит.';

  @override
  String get closeToTrayTitle => 'Закрывать в трей';

  @override
  String get closeToTraySubtitle =>
      'Закрытие окна сворачивает его в трей вместо выхода. Выход — через меню значка в трее или «Выход» в приложении.';

  @override
  String get randomZappingTitle => 'Случайное переключение';

  @override
  String get randomZappingSubtitle =>
      'Переключение каналов и таймер автопереключения выбирают случайный канал вместо следующего.';

  @override
  String get alwaysOnTopTitle => 'Поверх всех окон в полноэкранном режиме';

  @override
  String get alwaysOnTopSubtitle =>
      'Во время полноэкранного воспроизведения окно остаётся поверх других окон. Оконный предпросмотр остаётся обычным.';

  @override
  String get rememberPlacementTitle => 'Запоминать размер и положение окна';

  @override
  String get rememberPlacementSubtitle =>
      'Открывать окно там, где вы его оставили. Если монитор, на котором оно было, отключён, Windows сама выберет, где его открыть.';

  @override
  String get cardShapeTitle => 'Форма карточек фильмов и сериалов';

  @override
  String get cardShapeSubtitle =>
      '«Портрет» показывает постеры 2:3 целиком; «альбом» обрезает их до полосы 16:9 и вмещает гораздо больше названий на экране. Касается сетки постеров и обложек в строках списка на телефоне. Миниатюры «Продолжить просмотр» остаются альбомными в любом случае.';

  @override
  String get cardShapePortrait => 'Портрет';

  @override
  String get cardShapeLandscape => 'Альбом';

  @override
  String get movieQuickPlayTitle => 'Сразу включать фильмы';

  @override
  String get movieQuickPlaySubtitle =>
      'Выбор фильма сразу запускает воспроизведение, а не открывает карточку с кнопкой «Смотреть». Сохранённая позиция при этом используется. Для сериалов по-прежнему открывается карточка.';

  @override
  String get autoPlayNextTitle => 'Автовоспроизведение следующего видео';

  @override
  String get autoPlayNextSubtitle =>
      'Когда фильм или серия заканчивается, автоматически включается следующее в том же списке. Прямые эфиры не заканчиваются, поэтому там ничего не меняется.';

  @override
  String get nextBehaviorTitle => 'Следующее видео уже просмотрено';

  @override
  String get nextBehaviorSubtitle =>
      'Что делать с уже виденным названием, когда до него доходит воспроизведение: продолжить частично просмотренное и пропустить досмотренное — или всегда начинать заново. Касается автовоспроизведения и кнопки «Следующее» в плеере.';

  @override
  String get nextBehaviorContinueSkip => 'Продолжить / пропустить';

  @override
  String get nextBehaviorStartOver => 'Начать заново';

  @override
  String get playerClockTitle => 'Часы в плеере';

  @override
  String get playerClockSubtitle =>
      'Показывать текущее время: в верхней панели плеера, пока видны элементы управления, и в правом верхнем углу поверх картинки, когда они скрыты — на всех поверхностях.';

  @override
  String get playbackTimeTitle => 'Время воспроизведения в плеере';

  @override
  String get playbackTimeSubtitle =>
      'Показывать, на каком месте фильма или серии вы находитесь: в строке управления рядом с полосой прогресса и в правом нижнем углу поверх картинки, когда элементы управления скрыты. У прямых эфиров полосы прогресса нет, поэтому там ничего не меняется.';

  @override
  String get seekStepTitle => 'Шаг перемотки VOD';

  @override
  String get seekStepSubtitle =>
      'На сколько сдвигают фильм или серию Влево/Вправо на полосе прогресса и кнопки −/+ рядом с ней. У прямых эфиров полосы прогресса нет, поэтому там ничего не меняется.';

  @override
  String secondsShort(int seconds) {
    return '$seconds с';
  }

  @override
  String get channelNameTitle => 'Название канала в плеере';

  @override
  String get channelNameSubtitle =>
      'Показывать канал или название. Если включено, название остаётся в левом верхнем углу, пока элементы управления скрыты — зеркально часам справа вверху.';

  @override
  String get proxyTitle => 'Прокси';

  @override
  String get proxySubtitle =>
      '«Система» использует прокси устройства (Wi-Fi-сеть на телефоне, параметры Интернета в Windows). «Свой» использует сервер ниже, «Выкл» подключается напрямую. Постеры и обложки всегда сначала пробуют прямое соединение и только потом этот прокси. Видеопотоки идут по трём переключателям ниже, для которых этот режим должен быть включён.';

  @override
  String get proxyModeSystem => 'Система';

  @override
  String get proxyModeCustom => 'Свой';

  @override
  String get proxyModeOff => 'Выкл';

  @override
  String get proxyServerTitle => 'Сервер прокси';

  @override
  String get proxyServerSubtitle =>
      'Хост и порт для режима «Свой», например 192.168.1.4 и 8888. Сохранение адреса также переводит режим выше в «Свой». Список обхода остаётся таким, как его задаёт системный прокси.';

  @override
  String get proxyHostLabel => 'Хост';

  @override
  String get proxyPortLabel => 'Порт';

  @override
  String get proxyErrorHost => 'Введите имя хоста или IP-адрес.';

  @override
  String get proxyErrorPort => 'Порт должен быть числом от 1 до 65535.';

  @override
  String streamProxyTitle(String kind) {
    return 'Потоки через прокси: $kind';
  }

  @override
  String get streamProxyLiveSubtitle =>
      'Загружать сам поток канала через прокси выше. Выкл — каналы открываются напрямую.';

  @override
  String get streamProxyMovieSubtitle =>
      'Загружать потоки фильмов через прокси выше. Выкл — они открываются напрямую.';

  @override
  String get streamProxySeriesSubtitle =>
      'Загружать потоки серий через прокси выше. Выкл — они открываются напрямую.';

  @override
  String get kindLive => 'Прямой эфир';

  @override
  String get kindMovies => 'Фильмы';

  @override
  String get kindSeries => 'Сериалы';

  @override
  String get playerControlsTitle => 'Кнопки плеера';

  @override
  String get playerControlsSubtitle =>
      'Выберите, какие кнопки плеер показывает поверх картинки — включая телегид. Кнопка «Пауза» остаётся всегда.';

  @override
  String get playerControlsAll => 'Все';

  @override
  String playerControlsCount(int shown, int total) {
    return '$shown из $total';
  }

  @override
  String get doubleTapTitle => 'Двойной тап по картинке';

  @override
  String get doubleTapSubtitle =>
      'Двойной тап по левой половине — назад / предыдущее, по правой — вперёд / следующее. **Прямые эфиры всегда переключаются** — этот выбор для фильмов и серий: «Пред. / след.» переключает на соседнее название, «Перемотка» сдвигает на шаг перемотки VOD ниже.';

  @override
  String get doubleTapPrevNext => 'Пред. / след.';

  @override
  String get doubleTapSeek => 'Перемотка';

  @override
  String get swipeSidesTitle => 'Свайпы громкости и яркости';

  @override
  String get swipeSidesSubtitle =>
      'Вертикальный свайп по картинке меняет уровень: одна сторона — одно, другая — другое. Отключение звука по-прежнему кнопкой, а яркость действует только на этот плеер.';

  @override
  String get swipeVolumeLeft => 'Громкость слева';

  @override
  String get swipeBrightnessLeft => 'Яркость слева';

  @override
  String get backgroundTitle => 'Работать в фоне';

  @override
  String get backgroundSubtitle =>
      'Android может остановить свёрнутое приложение, и перезапущенный плеер теряет кнопки, которые приходят из приложения (след./пред., случайное переключение, меню темпа). Разрешите iptvs работать без ограничений батареи. На Samsung также проверьте «Уход за устройством» → «Батарея» → «Ограничения фоновой работы» и «Автозапуск».';

  @override
  String get backgroundAllowed => 'Разрешено';

  @override
  String get backgroundNotAllowed => 'Не разрешено';

  @override
  String get commonInstall => 'Установить';

  @override
  String get commonLater => 'Позже';

  @override
  String updateAvailableTitle(String version) {
    return 'Доступно обновление — $version';
  }

  @override
  String updateAvailableBody(String current, String version) {
    return 'У вас $current. Доступна версия $version.';
  }

  @override
  String get updateSkipVersion => 'Пропустить эту версию';

  @override
  String get updateActionUpdate => 'Обновить';

  @override
  String get updateActionViewRelease => 'Открыть релиз';

  @override
  String updateCheckFailed(String error) {
    return 'Не удалось проверить обновления: $error';
  }

  @override
  String get updateLatestVersion => 'У вас последняя версия';

  @override
  String releaseCheckFailed(String error) {
    return 'Не удалось проверить релиз: $error';
  }

  @override
  String get releaseNotFound => 'Опубликованный релиз не найден';

  @override
  String releaseOlderThanBuild(String version, String current) {
    return 'Последний релиз ($version) старше этой сборки ($current) — устанавливать нечего.';
  }

  @override
  String installReleaseTitle(String version) {
    return 'Установить релиз $version?';
  }

  @override
  String devReleaseBody(String current, String releaseVersion) {
    return 'Это сборка для разработки ($current).\n\nIPTVS Player $releaseVersion — опубликованный релиз. Он загружается с GitHub и перед установкой проверяется по опубликованному размеру и SHA-256.';
  }

  @override
  String devReleaseAndroidSameId(String package) {
    return '\n\nНа Android у этого релиза тот же идентификатор приложения ($package), поэтому он установится поверх этой сборки: одна иконка, данные приложения сохраняются. Если Android откажет из-за того, что сборки подписаны разными ключами, сначала удалите эту сборку.';
  }

  @override
  String devReleaseAndroidSeparate(String releasePackage, String buildPackage) {
    return '\n\nНа Android релиз установится как отдельное приложение ($releasePackage) рядом с этой сборкой ($buildPackage); удалите эту сборку после, если она больше не нужна.';
  }

  @override
  String pendingUpdateTitle(String version) {
    return 'Обновление готово к установке — $version';
  }

  @override
  String get pendingUpdateBody =>
      'Проверенное обновление уже загружено. Продолжить установку без повторной загрузки?';

  @override
  String get cachedUpdateExpired =>
      'Кэшированное обновление устарело — его нужно скачать заново';

  @override
  String get updateAllowInstalls =>
      'Обновление готово — разрешите установку приложений, чтобы продолжить';

  @override
  String get updateDownloadedResume =>
      'Обновление загружено — установку можно продолжить';

  @override
  String get updateNeedsElevation =>
      'Для обновления нужны права администратора — ничего не установлено';

  @override
  String get updateRestarting => 'Обновляем — приложение перезапустится…';

  @override
  String updateFailed(String error) {
    return 'Не удалось обновить: $error';
  }

  @override
  String get allowAppInstallsTitle => 'Разрешить установку приложений';

  @override
  String get allowAppInstallsBody =>
      'Чтобы обновляться из приложения, разрешите iptvs устанавливать приложения на следующем экране, затем снова нажмите «Обновить». Можно также скачать релиз со страницы релизов.';

  @override
  String get openInBrowser => 'Открыть в браузере';

  @override
  String get openSettings => 'Открыть настройки';

  @override
  String get downloadingUpdate => 'Загрузка обновления';

  @override
  String get helpTitle => 'Справка и о приложении';

  @override
  String get helpOpenFailed => 'Не удалось открыть веб-страницу.';

  @override
  String get helpAboutBody =>
      'IPTVS Player — бесплатный плеер с открытым кодом для тех IPTV-источников, к которым у вас уже есть доступ. В нём нет каналов — подключите свой портал Stalker, аккаунт Xtream или плейлист M3U либо попробуйте встроенное демо (без аккаунта). Облачная синхронизация необязательна.';

  @override
  String get helpForkBody =>
      'Эта сборка — форк оригинального IPTVS Player, поддерживается на github.com/SNBogdanov/iptvs. Оригинальный проект — github.com/GCHOfficial/iptvs. О проблемах этой сборки сообщайте в форк, а не в оригинальный проект.';

  @override
  String get helpUpdatesHeading => 'Обновления';

  @override
  String get helpSupportTitle => 'Поддержка';

  @override
  String get helpSupportSubtitle => 'Решение проблем и контакты';

  @override
  String get helpKnowledgeBaseTitle => 'База знаний';

  @override
  String get helpKnowledgeBaseSubtitle =>
      'Руководства по настройке, привязке и пульту ТВ';

  @override
  String get helpForkLinkTitle => 'Этот форк на GitHub';

  @override
  String get helpForkLinkSubtitle =>
      'Исходный код и трекер проблем этой сборки';

  @override
  String get helpOriginalTitle => 'Оригинальный проект';

  @override
  String get helpOriginalSubtitle =>
      'Оригинальный IPTVS Player, на котором основан форк';

  @override
  String get helpPrivacyTitle => 'Политика конфиденциальности';

  @override
  String get helpPrivacySubtitle => 'Что приложение хранит и передаёт';

  @override
  String get helpDeleteCloudTitle => 'Удалить облачный аккаунт';

  @override
  String get helpDeleteCloudSubtitle =>
      'Безвозвратно удалить необязательный аккаунт панели и его облачные данные';

  @override
  String helpLinkSemantics(String title, String subtitle) {
    return '$title. $subtitle. Откроется в браузере.';
  }

  @override
  String get updateTrackTitle => 'Канал обновлений GitHub';

  @override
  String get updateTrackBody =>
      '«Стабильный» получает обычные релизы. «Бета» — ещё и подписанные GitHub-пререлизы для тестирования. Возврат на «Стабильный» не откатывает приложение — он ждёт более новый стабильный релиз.';

  @override
  String get updateTrackStable => 'Стабильный';

  @override
  String get updateTrackBeta => 'Бета';

  @override
  String get helpCheckUpdates => 'Проверить обновления';

  @override
  String get helpCurrentVersion => 'Текущая версия';

  @override
  String helpVersion(String version) {
    return 'Версия $version';
  }

  @override
  String get helpReturnToRelease => 'Вернуться на релиз';

  @override
  String get helpReturnToReleaseSubtitle =>
      'Сборка для разработки — установить опубликованный релиз';

  @override
  String get profileHintDpad => 'Выберите профиль кнопками пульта';

  @override
  String get profileHintChoose => 'Выберите профиль, чтобы продолжить';

  @override
  String get profileWhoWatching => 'Кто смотрит?';

  @override
  String get profileSelectContinue => 'Выберите профиль, чтобы продолжить';

  @override
  String get profileAdd => 'Добавить профиль';

  @override
  String get profileNewTitle => 'Новый профиль';

  @override
  String get profileNameLabel => 'Имя профиля';

  @override
  String get profileNameHint => 'напр. Гостиная';

  @override
  String get profileCreate => 'Создать';

  @override
  String get profileCloudDefaultName => 'Облачный профиль';

  @override
  String get profileDefaultName => 'Профиль';

  @override
  String get profileLinkCloud => 'Привязать облачный аккаунт';

  @override
  String get profileConnectCloud => 'Подключить облачную синхронизацию';

  @override
  String get profileManage => 'Управление профилями';

  @override
  String get profileDone => 'Готово';

  @override
  String get profileSkip => 'Пропустить';

  @override
  String get profileChangePin => 'Сменить PIN';

  @override
  String get profileSetPin => 'Задать PIN';

  @override
  String get profileRemovePin => 'Удалить PIN';

  @override
  String get profileDelete => 'Удалить профиль';

  @override
  String get profileDeleteTitle => 'Удалить профиль?';

  @override
  String profileDeleteBody(String name) {
    return 'Удалить «$name»? Это действие необратимо.';
  }

  @override
  String get profileDeleteConfirm => 'Удалить';

  @override
  String profileSwitchTitle(String name) {
    return 'Переключиться на $name?';
  }

  @override
  String profileSwitchSummary(
    int added,
    int removed,
    int kept,
    String activeSource,
    String metadataState,
    int managed,
  ) {
    return 'Будет добавлено источников: $added, удалено: $removed, сохранено: $kept.\nАктивный источник: $activeSource.\nНастройки метаданных: $metadataState.\nИсточников под управлением облака: $managed.';
  }

  @override
  String get profileSwitchCloudPull =>
      '\nЗатем будет загружено последнее состояние панели.';

  @override
  String get profileSwitchActiveNone => 'нет';

  @override
  String get profileSwitchMetadataReplaced => 'заменены';

  @override
  String get profileSwitchMetadataUnchanged => 'без изменений';

  @override
  String get profileSwitchButton => 'Переключить профиль';

  @override
  String get profileMenuChange => 'Сменить профиль';

  @override
  String get profileMenuCloudSync => 'Облачная синхронизация';

  @override
  String get pinTitleSet => 'Задайте PIN';

  @override
  String get pinTitleConfirm => 'Подтвердите PIN';

  @override
  String get pinWrong => 'Неверный PIN. Попробуйте ещё раз.';

  @override
  String get pinMismatch => 'PIN-коды не совпали. Начните заново.';

  @override
  String get pinUnreadable =>
      'PIN этого профиля задан более новой версией приложения. Обновитесь, чтобы открыть его.';

  @override
  String pinCooling(int seconds) {
    return 'Слишком много попыток. Повторите через $seconds с.';
  }

  @override
  String get pinEnterPrompt => 'Введите PIN этого профиля.';

  @override
  String pinChoosePrompt(int digits, String name) {
    return 'Придумайте $digits-значный PIN для «$name».';
  }

  @override
  String get pinConfirmPrompt => 'Введите его ещё раз для подтверждения.';

  @override
  String get pinTypeKeyboard => 'Введите цифры с клавиатуры.';

  @override
  String pinDigitsEntered(int filled, int total) {
    return 'Введено цифр: $filled из $total';
  }

  @override
  String get pinBackspace => 'Стереть';

  @override
  String get commonDelete => 'Удалить';

  @override
  String get sourcesTitle => 'Источники';

  @override
  String get sourcesProfiles => 'Профили';

  @override
  String get sourcesMetadata => 'Метаданные';

  @override
  String get sourcesMetadataTooltip => 'Постеры, оценки и описания';

  @override
  String get sourcesPrivacySupport => 'Приватность и поддержка';

  @override
  String get sourcesAdd => 'Добавить источник';

  @override
  String get sourcesEditTitle => 'Изменить источник';

  @override
  String get sourcesEmpty => 'Источников пока нет — добавьте';

  @override
  String get sourcesDeleteTitle => 'Удалить источник?';

  @override
  String sourcesDeleteBody(String label) {
    return 'Удалить «$label»?';
  }

  @override
  String get sourcesMissingCredentials =>
      'У источника нет учётных данных. Разблокируйте профиль в панели (или отредактируйте источник), прежде чем активировать его.';

  @override
  String get sourcesMoveUp => 'Выше';

  @override
  String get sourcesMoveDown => 'Ниже';

  @override
  String get sourcesEdit => 'Изменить';

  @override
  String get sourcesActive => 'АКТИВЕН';

  @override
  String get sourcesNeedsAttention =>
      'Требует внимания — учётные данные заблокированы. Разблокируйте в панели.';

  @override
  String get sourcesDemoStreams => 'Демо-потоки';

  @override
  String sourcesCatchupSupported(String mode) {
    return 'Архив: $mode';
  }

  @override
  String get sourcesCatchupUnavailable => 'Архив недоступен';

  @override
  String get sourcesCatchupPlaylist => 'Архив зависит от плейлиста';

  @override
  String get sourcesEpgSupported => 'Телегид поддерживается';

  @override
  String get sourcesEpgUnavailable => 'Телегид недоступен';

  @override
  String get sourcesEpgPlaylist => 'Телегид зависит от плейлиста';

  @override
  String get sourcesResolutionProvider => 'Разрешение задаёт провайдер';

  @override
  String get sourcesResolutionPlaylist => 'Разрешение задаёт плейлист';

  @override
  String get sourcesResolutionFixed => 'Фиксированное разрешение';

  @override
  String get sourcesResolutionUnknown => 'Разрешение неизвестно';

  @override
  String get sourcesExpiryUnavailable => 'Срок недоступен';

  @override
  String get sourcesExpiryUnknown => 'Срок не указан';

  @override
  String get sourcesUnlimited => 'Безлимит';

  @override
  String sourcesExpiredOn(String date) {
    return 'Истёк $date';
  }

  @override
  String sourcesExpiresOn(String date) {
    return 'До $date';
  }

  @override
  String get sourcesTypeLabel => 'Тип';

  @override
  String get sourcesLabelOptional => 'Название (необязательно)';

  @override
  String get sourcesLabelHint => 'напр. Гостиная IPTV';

  @override
  String get sourceFieldPortal => 'URL портала';

  @override
  String get sourceFieldMac => 'MAC-адрес';

  @override
  String get sourceFieldHost => 'Хост';

  @override
  String get sourceFieldUsername => 'Логин';

  @override
  String get sourceFieldPassword => 'Пароль';

  @override
  String get sourceFieldPlaylist => 'URL плейлиста';

  @override
  String get sourceFieldEpg => 'URL EPG / XMLTV (необязательно)';

  @override
  String get sourceFieldUserAgent => 'User-Agent (необязательно)';

  @override
  String sourceFieldRequired(String label) {
    return 'Поле «$label» обязательно';
  }

  @override
  String get sourceFieldInvalidUrl =>
      'Введите корректный URL, начинающийся с http:// или https://';

  @override
  String get sourcesSaving => 'Сохранение';

  @override
  String get sourcesSave => 'Сохранить источник';

  @override
  String get metadataTitle => 'Метаданные';

  @override
  String get metadataProviderTitle => 'Провайдер метаданных';

  @override
  String get metadataProviderBody =>
      'Выберите предпочтительного провайдера постеров и описаний. Другой настроенный визуальный провайдер используется как запасной; MDBList по возможности добавляет оценки.';

  @override
  String get metadataTmdbLabel => 'Ключ API TMDB';

  @override
  String get metadataTmdbHint =>
      'Вставьте API-ключ v3 или Read Access Token v4';

  @override
  String get metadataTvdbLabel => 'Ключ API TVDB';

  @override
  String get metadataTvdbHint =>
      'Используется как основной или запасной визуальный провайдер';

  @override
  String get metadataTvdbPinLabel => 'PIN TVDB';

  @override
  String get metadataTvdbPinHint =>
      'Необязательный PIN для пользовательского ключа';

  @override
  String get metadataMdbListLabel => 'Ключ API MDBList';

  @override
  String get metadataMdbListHint => 'Необязательное дополнение оценками';

  @override
  String get metadataChangesApply =>
      'Изменения вступят в силу после возврата в библиотеку.';

  @override
  String get metadataAutoEnrichTitle => 'Автообогащение загруженных списков';

  @override
  String get metadataAutoEnrichSubtitle =>
      'Загружать метаданные в фоне после загрузки фильмов или сериалов.';

  @override
  String get metadataClearCache => 'Очистить кэш метаданных';

  @override
  String get metadataResetDisplay => 'Сбросить обогащённые данные';

  @override
  String get metadataClearTitle => 'Очистить кэш метаданных?';

  @override
  String get metadataClearBody =>
      'Это удалит кэшированные внешние метаданные. После этого обновите источник, чтобы вернуть названия и постеры провайдера до повторного обогащения.';

  @override
  String get metadataClearConfirm => 'Очистить';

  @override
  String get metadataClearedSnack => 'Кэш метаданных очищен';

  @override
  String get metadataSavedSnack => 'Настройки метаданных сохранены';

  @override
  String get metadataResetTitle => 'Сбросить обогащённые данные?';

  @override
  String get metadataResetBody =>
      'Это очистит внешние метаданные и, где возможно, вернёт отображаемые поля фильмов и сериалов из данных источника.';

  @override
  String get metadataResetConfirm => 'Сбросить';

  @override
  String get metadataResetSnack => 'Обогащённые данные сброшены';

  @override
  String get metadataSave => 'Сохранить';

  @override
  String sourceSettingsTitle(String name) {
    return '$name · настройки';
  }

  @override
  String get sourceSettingsAtLeastOneSection =>
      'Хотя бы один раздел должен оставаться видимым';

  @override
  String get sourceSettingsEpgSaved =>
      'Телегиды сохранены — применятся при следующей загрузке';

  @override
  String get sourceSettingsCatchupSaved => 'Настройки архива сохранены';

  @override
  String get sourceSettingsUpgradeFailed =>
      'Не удалось подключиться к панели Xtream по этому адресу — источник не изменён.';

  @override
  String get sourceSettingsUpgradeDone =>
      'Источник преобразован в Xtream. Теперь доступны Фильмы и Сериалы — отправьте изменения в облачную панель, чтобы они сохранились на других устройствах.';

  @override
  String get sourceSettingsCategoriesHint =>
      'Выключайте категории, чтобы скрыть их — и всё, что в них, — при просмотре этого источника.';

  @override
  String get sourceSettingsSearchCategories => 'Поиск категорий';

  @override
  String get sourceSettingsShowAll => 'Показать все';

  @override
  String get sourceSettingsHideAll => 'Скрыть все';

  @override
  String get sourceSettingsSectionsHeading => 'Разделы';

  @override
  String get sourceSettingsSectionsHint =>
      'Какие разделы предлагает этот источник. Скрытый раздел пропускается целиком — его вкладка, каталог и, для ТВ, панель предпросмотра. Хотя бы один должен остаться.';

  @override
  String get sourceSettingsLiveSection => 'Раздел «ТВ»';

  @override
  String get sourceSettingsMoviesSection => 'Раздел «Фильмы»';

  @override
  String get sourceSettingsSeriesSection => 'Раздел «Сериалы»';

  @override
  String get sourceSettingsLiveSectionHint =>
      'ТВ-каналы, их категории и панель предпросмотра.';

  @override
  String get sourceSettingsMoviesSectionHint =>
      'Вкладка «Фильмы» и её каталог.';

  @override
  String get sourceSettingsSeriesSectionHint =>
      'Вкладка «Сериалы» и её каталог.';

  @override
  String sourceSettingsTileTitle(String label, String state) {
    return '$label: $state';
  }

  @override
  String sourceSettingsToggleSemantics(
    String label,
    String state,
    String hint,
    String next,
  ) {
    return '$label: $state. $hint Нажмите, чтобы переключить на «$next».';
  }

  @override
  String get stateLowerOn => 'вкл';

  @override
  String get stateLowerOff => 'выкл';

  @override
  String get sourceSettingsResumeTitle => 'Возобновлять последний канал';

  @override
  String get sourceSettingsResumeHint =>
      'При запуске приложения ставить курсор на канал, который это устройство смотрело последним, и показывать его предпросмотр. Выкл — список каналов открывается как обычно.';

  @override
  String get sourceSettingsOnStartHeading => 'При запуске';

  @override
  String get sourceSettingsDwellTitle => 'Задержка автопереключения';

  @override
  String get sourceSettingsDwellHint =>
      'Сколько каждый канал остаётся на экране при автопереключении. Пока ни одна комбинация клавиш на это не влияет.';

  @override
  String sourceSettingsDwellSemantics(String value, String hint) {
    return 'Задержка автопереключения: $value. $hint Нажмите, чтобы изменить.';
  }

  @override
  String get dwellVeryFastHint =>
      'Очень быстро. Канал почти не успевает появиться на экране.';

  @override
  String get dwellDefaultHint =>
      'По умолчанию. Достаточно, чтобы понять, что за канал.';

  @override
  String get dwellRelaxedHint =>
      'Спокойный темп — для просмотра, а не перелистывания.';

  @override
  String get dwellSlowHint =>
      'Медленно. Подходит, если оставить идут каналы фоном.';

  @override
  String get dwellVerySlowHint => 'Очень медленно. Самый долгий из вариантов.';

  @override
  String get sourceSettingsRefreshTitle => 'Обновление каталога';

  @override
  String get sourceSettingsRefreshHint =>
      'Как часто в фоне загружаются новые каналы и фильмы. У телегида своё расписание. Нажмите, чтобы изменить.';

  @override
  String sourceSettingsRefreshSemantics(String value, String hint) {
    return 'Обновление каталога: $value. $hint';
  }

  @override
  String get refreshAtStartup => 'При запуске';

  @override
  String get refreshEvery6Hours => 'Каждые 6 часов';

  @override
  String get refreshEvery12Hours => 'Каждые 12 часов';

  @override
  String get refreshEvery24Hours => 'Каждые 24 часа';

  @override
  String get refreshEvery48Hours => 'Каждые 48 часов';

  @override
  String get sourceSettingsBufferTitle => 'Буфер воспроизведения';

  @override
  String sourceSettingsBufferValue(String value) {
    return 'Размер буфера: $value';
  }

  @override
  String sourceSettingsBufferSemantics(String label, String hint) {
    return 'Буфер воспроизведения: $label. $hint Нажмите, чтобы изменить.';
  }

  @override
  String get bufferSmall => 'Маленький';

  @override
  String get bufferNormal => 'Обычный';

  @override
  String get bufferLarge => 'Большой';

  @override
  String get bufferExtraLarge => 'Очень большой';

  @override
  String get bufferSmallHint =>
      'Воспроизведение начинается чуть быстрее, но короткий сбой сети чаще его прервёт.';

  @override
  String get bufferNormalHint =>
      'Сбалансированно. Подходит, если воспроизведение не прерывается.';

  @override
  String get bufferLargeHint =>
      'Переживает нестабильное соединение. Требует больше памяти; не поможет, если соединение просто слишком медленное.';

  @override
  String get bufferExtraLargeHint =>
      'Самый глубокий буфер. Заметно больше памяти, но всё равно не поможет, если соединение не успевает, или провайдер сбрасывает поток по таймеру.';

  @override
  String get sourceSettingsChannelSwitchingHeading => 'Переключение каналов';

  @override
  String get sourceSettingsMetadataHeading => 'Метаданные';

  @override
  String get sourceSettingsEnrichTitle => 'Обогащение метаданными';

  @override
  String get sourceSettingsEnrichHint =>
      'Дополнять фильмы и сериалы постерами, описаниями и оценками из TMDB/TVDB. Выкл — источник показывается точно так, как его отдаёт провайдер.';

  @override
  String get sourceSettingsAdvancedCatchup => 'Расширенный архив';

  @override
  String get sourceSettingsAdvancedCatchupHint =>
      'Оставьте пустыми, чтобы использовать значения провайдера. Фиксированное смещение важнее часового пояса.';

  @override
  String get sourceSettingsTimezoneLabel => 'Часовой пояс провайдера';

  @override
  String get sourceSettingsTimezoneHint => 'Europe/London или UTC';

  @override
  String get sourceSettingsOffsetLabel => 'Фиксированное смещение, мин';

  @override
  String get sourceSettingsOffsetHint => 'напр. 120';

  @override
  String get sourceSettingsDaysLabel => 'Максимум дней архива';

  @override
  String get sourceSettingsDaysHint => 'напр. 7';

  @override
  String get sourceSettingsSaveCatchup => 'Сохранить настройки архива';

  @override
  String get catchupErrTimezone =>
      'Укажите часовой пояс IANA, например Europe/London, UTC, или фиксированное смещение.';

  @override
  String get catchupErrOffset =>
      'Смещение должно быть числом минут от -840 до 840.';

  @override
  String get catchupErrDays => 'Окно архива должно быть от 1 до 365 дней.';

  @override
  String get sourceSettingsEpgGuidesHeading => 'Телегиды';

  @override
  String get sourceSettingsEpgGuidesHint =>
      'Дополнительные телегиды XMLTV, используются по порядку, чтобы заполнить каналы, которые не покрывает телегид выше. Канал обслуживается только одним телегидом.';

  @override
  String get builtInGuideXtream => 'Собственный телегид панели (xmltv.php)';

  @override
  String get builtInGuideStalker => 'Собственный телегид портала';

  @override
  String get builtInGuideM3uUrl => 'URL EPG, указанный в этом источнике';

  @override
  String get builtInGuideM3uTvg =>
      'Собственный телегид url-tvg плейлиста, если он есть';

  @override
  String get epgErrDuplicate => 'Этот телегид уже в списке.';

  @override
  String get sourceSettingsAddGuide => 'Добавить телегид';

  @override
  String get sourceSettingsSaveEpgGuides => 'Сохранить телегиды';

  @override
  String sourceSettingsGuideLabel(int position) {
    return 'Телегид $position';
  }

  @override
  String get sourceSettingsSourceTypeHeading => 'Тип источника';

  @override
  String get sourceSettingsSourceTypeHint =>
      'Этот URL плейлиста похож на панель Xtream. Как источник Xtream он также даёт Фильмы, Сериалы и срок подписки, которые плейлист передать не может.';

  @override
  String get sourceSettingsUpgradeTitle => 'Преобразовать в Xtream';

  @override
  String get sourceSettingsUpgradeSubtitle =>
      'Сначала проверит панель — если она не ответит, ничего не изменится.';

  @override
  String get sourceSettingsUpgradeAction => 'Преобразовать';

  @override
  String get sourceSettingsUpgradeSemantics =>
      'Преобразовать в Xtream: откроет Фильмы, Сериалы и срок подписки';

  @override
  String get sourceSettingsStreamFormatHeading => 'Формат ТВ-потока';

  @override
  String get sourceSettingsStreamFormatHeadingHint =>
      'Некоторые провайдеры отдают только один формат потока — переключите, если каналы не загружаются.';

  @override
  String get sourceSettingsStreamFormatTitle => 'Формат потока';

  @override
  String get streamFormatAuto => 'Автоматически';

  @override
  String get streamFormatTs => 'Всегда .ts';

  @override
  String get streamFormatM3u8 => 'Всегда .m3u8';

  @override
  String get streamFormatAutoHint =>
      'Следует формату каждого канала или умолчанию устройства.';

  @override
  String get streamFormatTsHint =>
      'ТВ-каналы всегда запрашиваются в формате .ts.';

  @override
  String get streamFormatM3u8Hint =>
      'ТВ-каналы всегда запрашиваются в формате .m3u8.';

  @override
  String get directSourceTitle => 'Использовать прямую ссылку провайдера';

  @override
  String get directSourceOnHint =>
      'Воспроизводит собственный адрес канала, если провайдер его даёт.';

  @override
  String get directSourceOffHint =>
      'Выкл — приложение само строит адрес канала, поэтому истекающая ссылка его не сломает.';

  @override
  String get sourceSettingsLiveTvHeading => 'ТВ';

  @override
  String get sourcesMoviesHeading => 'Фильмы';

  @override
  String get sourcesSeriesHeading => 'Сериалы';

  @override
  String get sourceSettingsNoCategoriesYet =>
      'Откройте этот источник один раз, чтобы загрузить его категории.';

  @override
  String get sourceSettingsNoCategoriesMatch =>
      'Нет категорий по вашему запросу.';

  @override
  String get cloudSyncTitle => 'Синхронизация с облаком';

  @override
  String get cloudSchemaLegacy =>
      'Сервер не сообщает версию схемы (старый сервер). Примените миграции базы данных, чтобы включить резервное копирование настроек устройств.';

  @override
  String cloudSchemaOutdated(int version, int current) {
    return 'Схема сервера $version; это приложение ожидает $current. Некоторые облачные функции отключены, пока сервер не будет обновлён.';
  }

  @override
  String cloudSchemaNewer(int version, int current) {
    return 'Схема сервера $version новее, чем у этого приложения ($current). Обновите приложение, чтобы использовать все облачные функции.';
  }

  @override
  String get cloudEncryptionOffTitle => 'Шифрование отключено?';

  @override
  String get cloudEncryptionOffBody =>
      'Продолжайте, только если вы сами отключили сквозное шифрование в панели. Если нет, это устройство начнёт отправлять учётные данные, которые сервер сможет прочитать.';

  @override
  String get cloudEncryptionOffConfirm => 'Я отключил его сам';

  @override
  String get cloudNoProfileToSync =>
      'Нет профиля для синхронизации — создайте его в панели.';

  @override
  String get cloudPairedPrefix => 'Подключено — ';

  @override
  String cloudSyncedSources(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Синхронизировано $count источника',
      many: 'Синхронизировано $count источников',
      few: 'Синхронизировано $count источника',
      one: 'Синхронизирован $count источник',
    );
    return '$_temp0';
  }

  @override
  String get cloudMetadataUpdatedSuffix => ' · метаданные обновлены';

  @override
  String get cloudCodeCopied => 'Код скопирован';

  @override
  String get cloudNoPanelAddress =>
      'Для этого сервера не настроен адрес панели.';

  @override
  String get cloudOpenLinkFailed =>
      'Не удалось открыть ссылку — откройте её вручную';

  @override
  String get cloudNoProfileSelected => 'Профиль не выбран.';

  @override
  String get cloudPanelChangedTitle => 'Панель изменилась';

  @override
  String get cloudPanelChangedBody =>
      'Этот профиль изменился в панели с момента последней синхронизации этого устройства. Отправка заменит эти более новые изменения.';

  @override
  String get cloudPanelChangedReplace => 'Заменить профиль в панели';

  @override
  String get cloudPushConfirmTitle => 'Отправить в панель?';

  @override
  String cloudPushConfirmBody(String profile) {
    return 'Это заменит список источников, настройки метаданных и избранное выбранного профиля ($profile) тем, что есть на этом устройстве. Всё, чего нет на этом устройстве, будет удалено из профиля.';
  }

  @override
  String get cloudPushAction => 'Отправить';

  @override
  String cloudPushedStatus(int count, String profile) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count источника',
      many: '$count источников',
      few: '$count источника',
      one: '$count источник',
    );
    return 'Отправлено: $_temp0 · метаданные · избранное · прогресс → $profile.';
  }

  @override
  String get cloudProfileFallbackName => 'профиль';

  @override
  String get cloudProfileFallbackThe => 'этот профиль';

  @override
  String get cloudServerEnterHttps => 'Введите адрес https://.';

  @override
  String get cloudServerNoConfig =>
      'По этому адресу нет конфигурации облака IPTVS. Можно ввести URL и ключ вручную.';

  @override
  String get cloudServerPanelRequired =>
      'Введите адрес панели — страницы, где вводится код подключения.';

  @override
  String get cloudServerCheckManual => 'Проверьте адрес и публикуемый ключ.';

  @override
  String get cloudServerReadFirst =>
      'Сначала прочитайте конфигурацию сервера или введите её вручную.';

  @override
  String cloudServerSaveFailed(String error) {
    return 'Не удалось сохранить сервер: $error';
  }

  @override
  String get cloudForgetServerTitle => 'Забыть этот сервер?';

  @override
  String get cloudForgetServerBody =>
      'Устройство будет отвязано, а облачные кэши удалены. Источники, избранное и прогресс, хранящиеся на этом устройстве, останутся.';

  @override
  String get cloudForgetAction => 'Забыть';

  @override
  String get cloudChangeAction => 'Изменить';

  @override
  String get cloudRestartRequiredTitle => 'Требуется перезапуск';

  @override
  String get cloudRestartRequiredBody =>
      'Облачный сервер сохранён. Закройте IPTVS и откройте заново, чтобы его использовать.';

  @override
  String get cloudRestartNow => 'Перезапустить';

  @override
  String get cloudCloseApp => 'Закрыть приложение';

  @override
  String get cloudLater => 'Позже';

  @override
  String cloudServerHost(String host) {
    return 'Сервер: $host';
  }

  @override
  String cloudSchemaLabel(int version) {
    return 'Схема $version';
  }

  @override
  String get cloudRestartApplyTitle => 'Перезапустите, чтобы применить сервер';

  @override
  String get cloudRestartApplyBody =>
      'Настройка сервера сохранена. Закройте IPTVS и откройте заново; до этого экран облака останется выключенным, чтобы не обращаться к прежнему серверу с новой настройкой.';

  @override
  String get cloudConnectServerTitle => 'Подключить облачный сервер';

  @override
  String get cloudConnectServerBody =>
      'Для облачной синхронизации нужен сервер: ваш собственный IPTVS cloud или общий. Введите его адрес; если он публикует конфигурацию, ключ будет прочитан автоматически.';

  @override
  String get cloudServerAddressLabel => 'Адрес сервера';

  @override
  String get cloudCheckServer => 'Проверить сервер';

  @override
  String cloudServerFound(String host) {
    return 'Найдено: $host';
  }

  @override
  String get cloudHideManualEntry => 'Скрыть ручной ввод';

  @override
  String get cloudEnterManual => 'Ввести URL и ключ вручную';

  @override
  String get cloudAnonKeyLabel => 'Публикуемый (anon) ключ';

  @override
  String get cloudAnonKeyHelper =>
      'Публичный по замыслу. Никогда не service_role.';

  @override
  String get cloudPanelAddressLabel => 'Адрес панели';

  @override
  String get cloudPanelAddressHelper => 'Где вводится код подключения.';

  @override
  String get cloudSaveServer => 'Сохранить сервер';

  @override
  String get cloudPairDeviceTitle => 'Подключить это устройство';

  @override
  String get cloudPairInstructions =>
      'Откройте панель на телефоне или компьютере, войдите и введите этот код в разделе «Устройства»:';

  @override
  String get cloudTapCodeToCopy => 'Нажмите на код, чтобы скопировать';

  @override
  String cloudDeviceWillAppear(String label) {
    return 'Это устройство будет отображаться как «$label». Другое имя можно задать в панели.';
  }

  @override
  String get cloudNewCode => 'Новый код';

  @override
  String get cloudUseDifferentServer => 'Использовать другой сервер';

  @override
  String get cloudDevicePaired => 'Это устройство подключено';

  @override
  String get cloudPairedBody =>
      'Синхронизируйте это устройство с профилем в панели. Загрузка заменяет облачные источники, метаданные и избранное здесь на данные профиля (источники, добавленные локально, сохраняются). Отправка выгружает набор этого устройства, заменяя набор профиля. Побеждает более новое изменение.';

  @override
  String get cloudPullNow => 'Загрузить сейчас';

  @override
  String get cloudPushToPanel => 'Отправить в панель';

  @override
  String get cloudAuthoriseAnotherDevice => 'Авторизовать другое устройство';

  @override
  String get cloudUnpairDevice => 'Отвязать это устройство';

  @override
  String get cloudDeviceAuthorised =>
      'Устройство авторизовано — оно завершит подключение само.';

  @override
  String get cloudCryptoOff =>
      'Сквозное шифрование: выкл (секреты защищены контролем доступа сервера и TLS).';

  @override
  String get cloudCryptoReady =>
      'Сквозное шифрование: вкл — устройство настроено и может синхронизировать учётные данные.';

  @override
  String get cloudCryptoLocked =>
      'Этот профиль использует сквозное шифрование. Откройте панель и разблокируйте его, чтобы завершить настройку этого устройства. До тех пор отправка отключена, а источники без сохранённых учётных данных требуют внимания.';

  @override
  String get cloudTurnedOffPurpose => 'Я намеренно отключил шифрование';

  @override
  String get cloudErrDowngraded =>
      'Этот профиль был защищён сквозным шифрованием, но сервер теперь сообщает, что оно выключено (или используется старый ключ). Ничего не отправляется в открытом виде. Откройте панель и проверьте настройки безопасности профиля.';

  @override
  String get cloudErrLocked =>
      'Этот профиль использует сквозное шифрование. Откройте панель и разблокируйте его, чтобы завершить настройку этого устройства.';

  @override
  String get cloudErrNotAllowed => 'Доступ запрещён.';

  @override
  String get cloudErrGenericServer =>
      'Синхронизация с облаком не удалась. Попробуйте ещё раз.';

  @override
  String get cloudErrGenericClient =>
      'Синхронизация с облаком не удалась. Проверьте подключение и попробуйте ещё раз.';

  @override
  String get cloudNoProfilesYet =>
      'Профилей пока нет — создайте профиль в панели, затем загрузите.';

  @override
  String get cloudProfileHeading => 'Профиль';

  @override
  String get cloudProfilePickHint =>
      'Выберите, какой профиль синхронизирует это устройство.';

  @override
  String get cloudProfileFallbackTitle => 'Профиль';

  @override
  String get connectDeviceTitle => 'Авторизовать устройство';

  @override
  String get connectDeviceInstructions =>
      'На телевизоре откройте синхронизацию с облаком — там показывается код и QR-код. Наведите камеру на QR-код или введите восемь символов ниже. Учётная запись облака этого устройства авторизует телевизор; вход в панель не нужен.';

  @override
  String connectDeviceCameraUnavailable(String code) {
    return 'Камера недоступна — введите код ниже.\n$code';
  }

  @override
  String get connectDeviceOrEnterCode => 'или введите код';

  @override
  String get connectDeviceCodeLabel => 'Код подключения';

  @override
  String get connectDeviceSubmit => 'Авторизовать это устройство';

  @override
  String get connectDeviceErrExpired =>
      'Этот код истёк или уже использован. Покажите на телевизоре новый код и попробуйте снова.';

  @override
  String get connectDeviceErrNotPaired =>
      'Это устройство ещё не привязано к облачной учётной записи, поэтому не может авторизовать другое.';

  @override
  String get connectDeviceErrOwnCode =>
      'Это собственный код этого устройства. Введите код, показанный на другом устройстве.';

  @override
  String connectDeviceErrGeneric(String error) {
    return 'Не удалось авторизовать устройство: $error';
  }

  @override
  String get diagnosticsTitle => 'Диагностика';

  @override
  String get diagnosticsCopyTooltip => 'Копировать';

  @override
  String get diagnosticsCopied => 'Диагностика скопирована';

  @override
  String get diagnosticsClearTooltip => 'Очистить';

  @override
  String get diagnosticsEmpty => 'Диагностических записей пока нет';

  @override
  String diagnosticsCacheLine(
    int channels,
    int programmes,
    int media,
    String lastRefresh,
    String epg,
  ) {
    return 'Кэш: $channels каналов · $programmes программ · $media медиа\nПоследнее обновление: $lastRefresh  EPG: $epg';
  }

  @override
  String get diagnosticsNever => 'никогда';

  @override
  String get diagnosticsRefreshStats => 'Обновить статистику кэша';

  @override
  String get diagnosticsReingest => 'Перестроить кэш источника';

  @override
  String get diagnosticsResourceCounters => 'Счётчики ресурсов (отладка)';

  @override
  String get diagnosticsRefreshCounters => 'Обновить счётчики';

  @override
  String get diagnosticsLoading => 'Загрузка…';

  @override
  String get diagnosticsNoCounters => 'Счётчики не сообщаются';

  @override
  String get commonClose => 'Закрыть';

  @override
  String get commonTryAgain => 'Повторить';

  @override
  String get epgTitle => 'Телегид';

  @override
  String get epgJumpToNow => 'К текущему времени';

  @override
  String get epgNoChannels => 'Нет каналов';

  @override
  String epgNoGuideData(String channel) {
    return '$channel · нет программы передач · OK — смотреть';
  }

  @override
  String get epgWatchCatchup => 'Смотреть архив';

  @override
  String get epgPlayLive => 'Смотреть эфир';

  @override
  String epgCellSemantics(
    String title,
    String channel,
    String start,
    String stop,
    int position,
    int total,
  ) {
    return '$title, $channel, с $start до $stop, $position из $total';
  }

  @override
  String get homeNoSourceTitle => 'Источник не настроен';

  @override
  String get homeNoSourceBody =>
      'Подключите свой IPTV-провайдер — портал Stalker, аккаунт Xtream или плейлист M3U. Для демо-режима аккаунт не нужен.';

  @override
  String get homeAddSource => 'Добавить источник';

  @override
  String get homeUseDemo => 'Демо-потоки';

  @override
  String get contentTabLive => 'ТВ';

  @override
  String get contentTabMovies => 'Фильмы';

  @override
  String get contentTabSeries => 'Сериалы';

  @override
  String get categoriesAll => 'Все категории';

  @override
  String get categoriesFavorites => 'Избранное';

  @override
  String get categoriesAllChannels => 'Все каналы';

  @override
  String get categoriesTitle => 'Категории';

  @override
  String get categoriesMultiHint =>
      'Нажмите, чтобы выбрать. Удерживайте категорию, чтобы добавить несколько.';

  @override
  String get categoriesApply => 'Применить';

  @override
  String categoriesCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count категории',
      many: '$count категорий',
      few: '$count категории',
      one: '$count категория',
    );
    return '$_temp0';
  }

  @override
  String get sortNewestFirst => 'Сначала новые';

  @override
  String get sortOldestFirst => 'Сначала старые';

  @override
  String get sortNameAZ => 'Название А–Я';

  @override
  String get sortNameZA => 'Название Я–А';

  @override
  String get sortAsProvided => 'Как у провайдера';

  @override
  String liveNowProgramme(String title) {
    return 'Сейчас · $title';
  }

  @override
  String liveNextProgramme(String title) {
    return 'Далее · $title';
  }

  @override
  String liveErrorLoadSource(String error) {
    return 'Не удалось загрузить источник.\n$error';
  }

  @override
  String get liveNoChannelsMatch => 'Нет подходящих каналов';

  @override
  String get liveSourceNoChannels =>
      'В этом источнике нет каналов — нажмите «Обновить» на панели или проверьте источник.';

  @override
  String get livePlaylistsHeading => 'Плейлисты';

  @override
  String liveCategorySemantics(String label, int position, int total) {
    return '$label, $position из $total';
  }

  @override
  String get livePointerTap => 'касание';

  @override
  String get livePointerClick => 'клик';

  @override
  String livePreviewHintFullscreenAgain(String pointer) {
    return 'OK или $pointer ещё раз — на весь экран';
  }

  @override
  String livePreviewHintFullscreen(String pointer) {
    return 'OK/Select или $pointer — на весь экран';
  }

  @override
  String livePreviewHintPreview(String pointer) {
    return 'OK или $pointer — предпросмотр';
  }

  @override
  String get livePreviewUnavailable => 'Предпросмотр недоступен';

  @override
  String get livePreviewBadge => 'Предпросмотр';

  @override
  String get liveNoProgrammeInfo => 'Нет информации о передаче';

  @override
  String get liveCatchupTooltip => 'Архив';

  @override
  String liveCatchupTitle(String channel) {
    return 'Архив · $channel';
  }

  @override
  String get liveToday => 'Сегодня';

  @override
  String get liveYesterday => 'Вчера';

  @override
  String get livePlayFullscreen => 'На весь экран';

  @override
  String get liveAddFavorite => 'В избранное';

  @override
  String get liveRemoveFavorite => 'Убрать из избранного';

  @override
  String liveFromSource(String source) {
    return ', из $source';
  }

  @override
  String livePositionSuffix(int position, int total) {
    return ', $position из $total';
  }

  @override
  String get liveSemanticsFavorite => ', в избранном';

  @override
  String get liveSemanticsNotFavorite => ', не в избранном';

  @override
  String mediaRemovedFromContinue(String title) {
    return 'Удалено из «Продолжить просмотр»: «$title»';
  }

  @override
  String get mediaUndo => 'Отменить';

  @override
  String mediaLoadMoviesFailed(String error) {
    return 'Не удалось загрузить фильмы.\n$error';
  }

  @override
  String mediaLoadSeriesFailed(String error) {
    return 'Не удалось загрузить сериалы.\n$error';
  }

  @override
  String get mediaNoUnwatchedMoviesMatch =>
      'Нет непросмотренных фильмов по запросу';

  @override
  String get mediaNoUnwatchedMovies => 'Нет непросмотренных фильмов';

  @override
  String get mediaNoUnwatchedSeriesMatch =>
      'Нет непросмотренных сериалов по запросу';

  @override
  String get mediaNoUnwatchedSeries => 'Нет непросмотренных сериалов';

  @override
  String get mediaShowWatched => 'Показать просмотренные';

  @override
  String get mediaNoMoviesMatch => 'Нет подходящих фильмов';

  @override
  String get mediaNoSeriesMatch => 'Нет подходящих сериалов';

  @override
  String get mediaSourceNoMovies =>
      'В этом источнике нет фильмов — нажмите «Обновить» на панели или проверьте источник.';

  @override
  String get mediaSourceNoSeries =>
      'В этом источнике нет сериалов — нажмите «Обновить» на панели или проверьте источник.';

  @override
  String get mediaChooseCategoryMovies =>
      'Выберите категорию, чтобы загрузить фильмы.';

  @override
  String get mediaChooseCategorySeries =>
      'Выберите категорию, чтобы загрузить сериалы.';

  @override
  String get mediaLessThanMinLeft => 'Осталось меньше минуты';

  @override
  String mediaMinutesLeft(int minutes) {
    return 'Осталось $minutes мин';
  }

  @override
  String mediaHoursLeft(int hours) {
    return 'Осталось $hours ч';
  }

  @override
  String mediaHoursMinutesLeft(int hours, int minutes) {
    return 'Осталось $hours ч $minutes мин';
  }

  @override
  String mediaSeasonEpisodeShort(int season, int episode) {
    return 'S$season · E$episode';
  }

  @override
  String mediaSeasonEpisodeSemantics(int season, int episode) {
    return 'сезон $season серия $episode';
  }

  @override
  String get mediaContinueWatching => 'Продолжить просмотр';

  @override
  String mediaRemoveFromContinue(String title) {
    return 'Убрать «$title» из «Продолжить просмотр»';
  }

  @override
  String get mediaRemove => 'Убрать';

  @override
  String commonPositionOf(int position, int total) {
    return '$position из $total';
  }

  @override
  String get mediaFavorite => 'В избранном';

  @override
  String get mediaWatched => 'Просмотрено';

  @override
  String mediaPercentWatched(int percent) {
    return 'Просмотрено $percent%';
  }

  @override
  String mediaMetadataRefreshFailed(String error) {
    return 'Не удалось обновить метаданные: $error';
  }

  @override
  String mediaSourceTitle(String title) {
    return 'Название у источника: $title';
  }

  @override
  String mediaResumeFrom(String position) {
    return 'Продолжить с $position';
  }

  @override
  String get mediaPlay => 'Смотреть';

  @override
  String get mediaFromStart => 'С начала';

  @override
  String get mediaProviderMetadata => 'Метаданные провайдера';

  @override
  String get mediaRefreshMetadata => 'Обновить метаданные';

  @override
  String get mediaJustNow => 'только что';

  @override
  String mediaMinutesAgo(int minutes) {
    return '$minutes мин назад';
  }

  @override
  String mediaHoursAgo(int hours) {
    return '$hours ч назад';
  }

  @override
  String mediaDaysAgo(int days) {
    return '$days дн. назад';
  }

  @override
  String mediaLoadSeasonsFailed(String error) {
    return 'Не удалось загрузить сезоны: $error';
  }

  @override
  String get mediaNoSeasons => 'Сезоны не найдены';

  @override
  String mediaSeasonLower(int season) {
    return 'сезон $season';
  }

  @override
  String mediaSeasonTitle(int season) {
    return 'Сезон $season';
  }

  @override
  String mediaLoadEpisodesFailed(String error) {
    return 'Не удалось загрузить серии: $error';
  }

  @override
  String get mediaNoEpisodes => 'Серии не найдены';

  @override
  String get categoriesFavoritesAllSources => 'Избранное · все источники';

  @override
  String categoriesMultiMore(String first, int more) {
    return '$first + ещё $more';
  }

  @override
  String get appBarLastChannel => 'Последний канал';

  @override
  String get appBarHelp => 'Справка';

  @override
  String get appBarRefresh => 'Обновить';

  @override
  String get refreshFromSource => 'Обновить из источника';

  @override
  String get pressBackAgainToExit => 'Нажмите «Назад» ещё раз для выхода';

  @override
  String playbackErrorPlay(String error) {
    return 'Не удалось воспроизвести: $error';
  }

  @override
  String playbackErrorCatchup(String error) {
    return 'Не удалось воспроизвести архив: $error';
  }

  @override
  String playbackErrorOpen(String error) {
    return 'Не удалось открыть: $error';
  }

  @override
  String get catchupNoGuideCached =>
      'Для этого канала пока нет сохранённого телегида для архива';

  @override
  String liveChannelsCount(String count) {
    return '$count каналов';
  }

  @override
  String liveStatusCachedSynced(String ago) {
    return ' · из кэша, синхр. $ago';
  }

  @override
  String liveStatusSynced(String ago) {
    return ' · синхр. $ago';
  }

  @override
  String get liveStatusUpdatingGuide => ' · обновление телегида…';

  @override
  String get liveStatusGuideUnavailable => ' · телегид недоступен';

  @override
  String get mediaNounMovies => 'фильмов';

  @override
  String get mediaNounSeries => 'сериалов';

  @override
  String mediaStatusFound(String count, String noun) {
    return 'Найдено $count $noun';
  }

  @override
  String mediaStatusShowingOf(String count, String total, String noun) {
    return 'Показано $count из $total $noun';
  }

  @override
  String mediaStatusShowing(String count, String noun) {
    return 'Показано $count $noun';
  }

  @override
  String get mediaStatusInFavorites => ' · избранное';

  @override
  String mediaStatusInCategory(String category) {
    return ' · $category';
  }

  @override
  String get mediaStatusWatchedHidden => ' · просмотренные скрыты';

  @override
  String mediaStatusPages(int loaded, int total) {
    return ' · стр. $loaded/$total';
  }

  @override
  String get mediaSearchingProvider => 'Поиск у провайдера...';

  @override
  String mediaRefreshingProgress(String done, String total) {
    return 'Обновление метаданных $done/$total · нажмите стоп для отмены';
  }

  @override
  String get mediaRefreshing =>
      'Обновление метаданных · нажмите стоп для отмены';

  @override
  String get mediaCancelMetadataRefresh => 'Отменить обновление метаданных';

  @override
  String get mediaRefreshDisplayedMetadata =>
      'Обновить метаданные отображённых';

  @override
  String get mediaJumpToFirstUnwatched => 'К первому непросмотренному';

  @override
  String get mediaShowWatchedMovies => 'Показать просмотренные фильмы';

  @override
  String get mediaHideWatchedMovies => 'Скрыть просмотренные фильмы';

  @override
  String get searchChannels => 'Поиск каналов';

  @override
  String get searchMovies => 'Поиск фильмов';

  @override
  String get searchSeries => 'Поиск сериалов';

  @override
  String get playerPause => 'Пауза';

  @override
  String get playerPlay => 'Воспроизвести';

  @override
  String get playerPrevious => 'Предыдущий';

  @override
  String get playerNext => 'Следующий';

  @override
  String get playerPreviousWithKey => 'Предыдущий (PgUp)';

  @override
  String get playerNextWithKey => 'Следующий (PgDown)';

  @override
  String get playerMute => 'Без звука';

  @override
  String get playerBackToPlayer => 'Вернуться в плеер';

  @override
  String get playerBackToPlayerFullscreen => 'Вернуться в плеер, на весь экран';

  @override
  String get playerClose => 'Закрыть';

  @override
  String get playerCloseApplication => 'Закрыть приложение';

  @override
  String get playerExit => 'Выход';

  @override
  String get playerBack => 'Назад';

  @override
  String playerBackSeconds(int seconds) {
    return 'Назад на $seconds с';
  }

  @override
  String playerForwardSeconds(int seconds) {
    return 'Вперёд на $seconds с';
  }

  @override
  String get playerRandomZapping => 'Случайное переключение';

  @override
  String get playerRandomZappingKey => 'Случайное переключение (Ctrl+R)';

  @override
  String get playerAutoSwitch => 'Автопереключение каналов';

  @override
  String get playerAutoSwitchKey => 'Автопереключение каналов (Ctrl+Z)';

  @override
  String get playerChannelList => 'Список каналов';

  @override
  String get playerChannelListKey => 'Список каналов (G)';

  @override
  String get playerGoToLive => 'К эфиру';

  @override
  String get playerAddFavorite => 'В избранное';

  @override
  String get playerRemoveFavorite => 'Убрать из избранного';

  @override
  String get playerStreamInfo => 'Информация о потоке';

  @override
  String get playerPictureInPicture => 'Картинка в картинке';

  @override
  String get playerPictureInPictureKey => 'Картинка в картинке (P)';

  @override
  String get playerLeaveFullscreenKey => 'Выйти из полноэкранного (F)';

  @override
  String get playerFullscreenKey => 'На весь экран (F)';

  @override
  String playerEpgNextStrip(String range, String title) {
    return 'Далее · $range · $title';
  }

  @override
  String playerProgrammeNextLine(String start, String stop, String title) {
    return '  •  Далее $start – $stop · $title';
  }

  @override
  String get playerNothingHere => 'Здесь пусто';

  @override
  String get playerAudioTrack => 'Аудиодорожка';

  @override
  String get playerSubtitles => 'Субтитры';

  @override
  String get playerPlaybackSpeed => 'Скорость воспроизведения';

  @override
  String get playerSpeedNormal => 'Обычная (1.0×)';

  @override
  String get playerInfoResolution => 'Разрешение';

  @override
  String get playerInfoDynamicRange => 'Динамический диапазон';

  @override
  String get playerInfoVideo => 'Видео';

  @override
  String get playerInfoAudio => 'Аудио';

  @override
  String get playerInfoFrameRate => 'Частота кадров';

  @override
  String get playerAspectPinnedTooltip =>
      'Закреплено для этого канала — удерживайте для меню';

  @override
  String get playerAspectCycleTooltip =>
      'Переключить соотношение сторон — удерживайте, чтобы закрепить для канала';

  @override
  String playerAspectSemanticsPinned(String label) {
    return 'Соотношение сторон: $label, закреплено';
  }

  @override
  String playerAspectSemantics(String label) {
    return 'Соотношение сторон: $label';
  }

  @override
  String get playerAspectUseGlobal => 'Как в настройках';

  @override
  String get aspectFit => 'По размеру';

  @override
  String get aspectFill => 'Заполнить';

  @override
  String get aspectStretch => 'Растянуть';

  @override
  String get playerSubtitleAuto => 'Авто';

  @override
  String get playerSubtitleOff => 'Выкл';

  @override
  String playerSubtitleFallback(String id) {
    return 'Субтитры $id';
  }

  @override
  String get playerCodecUnknown => 'Неизвестно';

  @override
  String get playerReconnecting => 'Переподключение…';

  @override
  String get playerErrorIgnore => 'Пропустить';

  @override
  String get playerErrorRetry => 'Повторить';

  @override
  String get playerLiveBadge => 'ЭФИР';

  @override
  String get zapRangeChannels => 'Каналы';

  @override
  String get zapRandomOn => 'Случайное переключение вкл';

  @override
  String get zapRandomOff => 'Случайное переключение выкл';

  @override
  String zapAutoSwitchEvery(int seconds) {
    return 'Автопереключение каждые $seconds с';
  }

  @override
  String zapNoChannelsIn(String category) {
    return 'Нет каналов в «$category»';
  }

  @override
  String get zapNoCategories => 'Нет категорий';

  @override
  String get zapNoGuideForToday => 'Нет телегида на сегодня';

  @override
  String get zapOnNow => 'В ЭФИРЕ';

  @override
  String get zapCatchup => 'АРХИВ';

  @override
  String zapAutoSwitchOn(int seconds) {
    return 'Автопереключение вкл · $seconds с';
  }

  @override
  String get zapAutoSwitchOff => 'Автопереключение выкл';

  @override
  String zapCountdown(int seconds) {
    return '$seconds с';
  }

  @override
  String zapHoldSwitching(int period) {
    return '$period с · переключение';
  }

  @override
  String zapHoldQuickList(int period) {
    return '$period с · список открыт';
  }

  @override
  String zapHoldOneChannel(int period) {
    return '$period с · один канал';
  }

  @override
  String zapHoldHidden(int period) {
    return '$period с · скрыто';
  }

  @override
  String get playerControlsGroupTransport => 'Транспорт';

  @override
  String get playerControlsGroupButtons => 'Кнопки';

  @override
  String get playerControlsFooter =>
      'Play/pause показывается всегда: без него нажать будет нечего.';

  @override
  String get playerControlPrevNext => 'Предыдущий / следующий';

  @override
  String playerControlSeek(int step) {
    return 'Назад / вперёд $step с';
  }

  @override
  String get playerControlMute => 'Без звука';

  @override
  String get playerControlVolume => 'Полоса громкости';

  @override
  String get playerControlQuickList => 'Список каналов';

  @override
  String get playerControlGuide => 'Телегид';

  @override
  String get playerControlFavorite => 'Избранное';

  @override
  String get playerControlSubtitles => 'Субтитры';

  @override
  String get playerControlAspect => 'Соотношение сторон';

  @override
  String get playerControlPip => 'Картинка в картинке';

  @override
  String get playerControlInfo => 'Информация о потоке';

  @override
  String get playerControlSubPrevNext =>
      'Переход к предыдущему или следующему каналу (или фильму) из плеера.';

  @override
  String playerControlSubSeek(int step) {
    return 'Кнопки «-$step с» и «+$step с». Только фильмы и серии — в эфире нет позиции для перемотки. Шаг меняется в настройке «Шаг перемотки VOD».';
  }

  @override
  String get playerControlSubMute => 'Кнопка отключения звука.';

  @override
  String get playerControlSubVolume =>
      'Ползунок громкости рядом с кнопкой «Без звука». Системные клавиши громкости устройства работают в любом случае.';

  @override
  String get playerControlSubQuickList =>
      'Кнопка списка каналов в эфире, когда доступно переключение каналов.';

  @override
  String get playerControlSubGuide =>
      'Кнопка-календарь в эфире. Открывает телегид на канале, который вы смотрите; долгое нажатие на картинку делает то же самое, поэтому кнопку можно скрыть без потери телегида.';

  @override
  String get playerControlSubFavorite => 'Звёздочка избранного на ТВ-канале.';

  @override
  String get playerControlSubSubtitles =>
      'Меню субтитров, если в потоке есть дорожка субтитров.';

  @override
  String get playerControlSubAspect => 'Кнопка соотношения сторон.';

  @override
  String get playerControlSubPip =>
      'Кнопка «Картинка в картинке», если устройство её поддерживает.';

  @override
  String get playerControlSubInfo => 'Кнопка информации о потоке.';
}
