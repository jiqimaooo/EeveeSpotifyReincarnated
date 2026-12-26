import EeveeSpotifyC
import UIKit

/// Apple Music-style in-backdrop "Playing Next" queue view embedded directly inside
/// `AppleMusicPlayerContainerViewController` so opening the queue never dismisses the player.
@available(iOS 15.0, *)
final class AppleMusicQueueView: UIView, UITableViewDataSource, UITableViewDelegate {
    private let headerView = UIView()
    private let sectionTitleLabel = UILabel()
    private let shuffleButton = AppleMusicIconPillButton(shape: .roundedSquare(9), restingFillColor: UIColor.white.withAlphaComponent(0.14))
    private let repeatButton = AppleMusicIconPillButton(shape: .roundedSquare(9), restingFillColor: UIColor.white.withAlphaComponent(0.14))

    private let tableContainer = UIView()
    private let edgeFadeMask = CAGradientLayer()
    private let tableView = UITableView(frame: .zero, style: .plain)
    private let emptyLabel = UILabel()
    private let footerContainer = UIView()
    private let openNativeQueueButton = UIButton(type: .system)

    private var tracks: [KaraokeUpcomingTrackSnapshot] = []
    private let feedback = UIImpactFeedbackGenerator(style: .light)
    private var cacheObserver: NSObjectProtocol?
    private var lastFooterWidth: CGFloat = 0

    var onSelectTrack: ((Int, String) -> Void)?
    var onToggleShuffle: (() -> Void)?
    var onCycleRepeat: (() -> Void)?
    var onOpenNativeQueue: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        overrideUserInterfaceStyle = .dark
        EeveeMarkGlassOwnView(self)

        headerView.backgroundColor = .clear
        addSubview(headerView)

        sectionTitleLabel.text = "player_playing_next".localized
        sectionTitleLabel.font = .systemFont(ofSize: 17, weight: .bold)
        sectionTitleLabel.textColor = .white
        headerView.addSubview(sectionTitleLabel)

        shuffleButton.setSymbol("shuffle", pointSize: 14.5, weight: .semibold)
        shuffleButton.inactiveTintColor = UIColor.white.withAlphaComponent(0.86)
        shuffleButton.activeTintColor = UIColor(white: 0.12, alpha: 1.0)
        shuffleButton.activeFillColor = UIColor.white.withAlphaComponent(0.88)
        shuffleButton.button.addTarget(self, action: #selector(handleShuffleTap), for: .touchUpInside)
        headerView.addSubview(shuffleButton)

        repeatButton.setSymbol("repeat", pointSize: 14.5, weight: .semibold)
        repeatButton.inactiveTintColor = UIColor.white.withAlphaComponent(0.86)
        repeatButton.activeTintColor = UIColor(white: 0.12, alpha: 1.0)
        repeatButton.activeFillColor = UIColor.white.withAlphaComponent(0.88)
        repeatButton.button.addTarget(self, action: #selector(handleRepeatTap), for: .touchUpInside)
        headerView.addSubview(repeatButton)

        tableContainer.backgroundColor = .clear
        addSubview(tableContainer)

        edgeFadeMask.startPoint = CGPoint(x: 0.5, y: 0.0)
        edgeFadeMask.endPoint = CGPoint(x: 0.5, y: 1.0)
        edgeFadeMask.colors = [
            UIColor.clear.cgColor,
            UIColor.white.cgColor,
            UIColor.white.cgColor,
            UIColor.clear.cgColor,
        ]
        edgeFadeMask.locations = [0.0, 0.04, 0.92, 1.0]
        tableContainer.layer.mask = edgeFadeMask

        tableView.backgroundColor = .clear
        tableView.separatorStyle = .none
        tableView.showsVerticalScrollIndicator = false
        tableView.rowHeight = 62
        tableView.contentInset = UIEdgeInsets(top: 6, left: 0, bottom: 20, right: 0)
        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(QueueTrackCell.self, forCellReuseIdentifier: QueueTrackCell.reuseId)
        tableContainer.addSubview(tableView)

        footerContainer.frame = CGRect(x: 0, y: 0, width: 320, height: 64)
        footerContainer.backgroundColor = .clear
        openNativeQueueButton.setTitle("player_manage_full_queue".localized, for: .normal)
        openNativeQueueButton.titleLabel?.font = .systemFont(ofSize: 13.5, weight: .semibold)
        openNativeQueueButton.setTitleColor(UIColor.white.withAlphaComponent(0.76), for: .normal)
        openNativeQueueButton.backgroundColor = UIColor.white.withAlphaComponent(0.14)
        openNativeQueueButton.layer.cornerCurve = .continuous
        openNativeQueueButton.layer.cornerRadius = 16
        openNativeQueueButton.addTarget(self, action: #selector(handleOpenNativeQueue), for: .touchUpInside)
        footerContainer.addSubview(openNativeQueueButton)
        tableView.tableFooterView = footerContainer

        emptyLabel.text = "player_queue_empty".localized
        emptyLabel.font = .systemFont(ofSize: 16, weight: .semibold)
        emptyLabel.textColor = UIColor.white.withAlphaComponent(0.54)
        emptyLabel.textAlignment = .center
        emptyLabel.isHidden = true
        tableContainer.addSubview(emptyLabel)

        cacheObserver = NotificationCenter.default.addObserver(
            forName: .eeveeArtworkCacheDidStore,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self, !self.isHidden else { return }
            for cell in self.tableView.visibleCells {
                (cell as? QueueTrackCell)?.retryFromCacheIfPlaceholder()
            }
        }
    }

    deinit {
        if let cacheObserver {
            NotificationCenter.default.removeObserver(cacheObserver)
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let hPad: CGFloat = min(32, max(24, bounds.width * 0.072))
        let headerH: CGFloat = 46
        headerView.frame = CGRect(x: 0, y: 0, width: bounds.width, height: headerH)

        let pillW: CGFloat = 40
        let pillH: CGFloat = 30
        let pillGap: CGFloat = 10
        repeatButton.frame = CGRect(x: bounds.width - hPad - pillW, y: (headerH - pillH) * 0.5, width: pillW, height: pillH)
        shuffleButton.frame = CGRect(x: repeatButton.frame.minX - pillGap - pillW, y: (headerH - pillH) * 0.5, width: pillW, height: pillH)
        sectionTitleLabel.frame = CGRect(x: hPad, y: 0, width: max(80, shuffleButton.frame.minX - hPad - 12), height: headerH)

        tableContainer.frame = CGRect(x: 0, y: headerH, width: bounds.width, height: max(80, bounds.height - headerH))
        edgeFadeMask.frame = tableContainer.bounds
        tableView.frame = tableContainer.bounds
        emptyLabel.frame = CGRect(x: hPad, y: tableContainer.bounds.height * 0.32, width: max(120, bounds.width - hPad * 2), height: 40)

        if abs(bounds.width - lastFooterWidth) > 0.5 {
            lastFooterWidth = bounds.width
            let btnSize = openNativeQueueButton.sizeThatFits(CGSize(width: bounds.width - hPad * 2, height: 32))
            let btnW = min(bounds.width - hPad * 2, ceil(btnSize.width) + 32)
            footerContainer.frame = CGRect(x: 0, y: 0, width: bounds.width, height: 64)
            openNativeQueueButton.frame = CGRect(x: (bounds.width - btnW) * 0.5, y: 16, width: btnW, height: 32)
            tableView.tableFooterView = footerContainer
        }
    }

    func update(snapshot: KaraokePlaybackSnapshot) {
        let changed = tracks != snapshot.upcomingTracks
        tracks = snapshot.upcomingTracks

        let baseTitle = "player_playing_next".localized
        sectionTitleLabel.text = tracks.isEmpty ? baseTitle : "\(baseTitle) \u{00B7} \(tracks.count)"

        shuffleButton.isSelectedState = snapshot.isShuffling
        shuffleButton.alpha = snapshot.canToggleShuffle ? 1.0 : 0.42
        shuffleButton.isUserInteractionEnabled = true

        switch snapshot.repeatMode {
        case .off:
            repeatButton.setSymbol("repeat", pointSize: 14.5, weight: .semibold)
            repeatButton.isSelectedState = false
        case .context:
            repeatButton.setSymbol("repeat", pointSize: 14.5, weight: .semibold)
            repeatButton.isSelectedState = true
        case .track:
            repeatButton.setSymbol("repeat.1", pointSize: 14.5, weight: .semibold)
            repeatButton.isSelectedState = true
        }
        repeatButton.alpha = snapshot.canToggleRepeat ? 1.0 : 0.42
        repeatButton.isUserInteractionEnabled = true

        emptyLabel.isHidden = !tracks.isEmpty
        if changed {
            tableView.reloadData()
        }
    }

    func scrollToTop(animated: Bool) {
        guard !tracks.isEmpty else { return }
        tableView.setContentOffset(CGPoint(x: 0, y: -tableView.contentInset.top), animated: animated)
    }

    func shakeShuffleRejected() {
        shuffleButton.shakeRejected()
    }

    func shakeRepeatRejected() {
        repeatButton.shakeRejected()
    }

    // MARK: - UITableViewDataSource / Delegate

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        tracks.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        guard indexPath.row >= 0, indexPath.row < tracks.count,
              let cell = tableView.dequeueReusableCell(withIdentifier: QueueTrackCell.reuseId, for: indexPath) as? QueueTrackCell else {
            return UITableViewCell()
        }
        let item = tracks[indexPath.row]
        cell.configure(with: item)
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard indexPath.row >= 0, indexPath.row < tracks.count else { return }
        feedback.impactOccurred(intensity: 0.6)
        let track = tracks[indexPath.row]
        onSelectTrack?(indexPath.row, track.trackURI)
    }

    @objc private func handleShuffleTap() {
        feedback.impactOccurred(intensity: 0.5)
        onToggleShuffle?()
    }

    @objc private func handleRepeatTap() {
        feedback.impactOccurred(intensity: 0.5)
        onCycleRepeat?()
    }

    @objc private func handleOpenNativeQueue() {
        feedback.impactOccurred(intensity: 0.5)
        onOpenNativeQueue?()
    }

    // MARK: - Cell

    private final class QueueTrackCell: UITableViewCell {
        static let reuseId = "AppleMusicQueueTrackCell"

        private let coverImageView = UIImageView()
        private let placeholderGlyph = UIImageView()
        private let titleLabel = UILabel()
        private let artistLabel = UILabel()
        private let chevronIcon = UIImageView()
        private let highlightBackdrop = UIView()
        private var boundArtworkURL: String?
        private var boundTrackId: String?

        override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
            super.init(style: style, reuseIdentifier: reuseIdentifier)
            backgroundColor = .clear
            contentView.backgroundColor = .clear
            selectionStyle = .none
            overrideUserInterfaceStyle = .dark
            EeveeMarkGlassOwnView(self)

            highlightBackdrop.backgroundColor = UIColor.white.withAlphaComponent(0.10)
            highlightBackdrop.layer.cornerCurve = .continuous
            highlightBackdrop.layer.cornerRadius = 10
            highlightBackdrop.alpha = 0
            contentView.addSubview(highlightBackdrop)

            coverImageView.contentMode = .scaleAspectFill
            coverImageView.clipsToBounds = true
            coverImageView.backgroundColor = UIColor.white.withAlphaComponent(0.12)
            coverImageView.layer.cornerCurve = .continuous
            coverImageView.layer.cornerRadius = 6.5
            contentView.addSubview(coverImageView)

            let noteCfg = UIImage.SymbolConfiguration(pointSize: 16, weight: .medium)
            placeholderGlyph.image = UIImage(systemName: "music.note", withConfiguration: noteCfg)?.withRenderingMode(.alwaysTemplate)
            placeholderGlyph.tintColor = UIColor.white.withAlphaComponent(0.38)
            placeholderGlyph.contentMode = .center
            coverImageView.addSubview(placeholderGlyph)

            titleLabel.font = .systemFont(ofSize: 15.5, weight: .semibold)
            titleLabel.textColor = .white
            titleLabel.numberOfLines = 1
            titleLabel.lineBreakMode = .byTruncatingTail
            contentView.addSubview(titleLabel)

            artistLabel.font = .systemFont(ofSize: 13.5, weight: .regular)
            artistLabel.textColor = UIColor.white.withAlphaComponent(0.64)
            artistLabel.numberOfLines = 1
            artistLabel.lineBreakMode = .byTruncatingTail
            contentView.addSubview(artistLabel)

            let cfg = UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
            chevronIcon.image = UIImage(systemName: "play.fill", withConfiguration: cfg)?.withRenderingMode(.alwaysTemplate)
            chevronIcon.tintColor = UIColor.white.withAlphaComponent(0.32)
            chevronIcon.contentMode = .center
            contentView.addSubview(chevronIcon)
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func prepareForReuse() {
            super.prepareForReuse()
            boundArtworkURL = nil
            boundTrackId = nil
            coverImageView.image = nil
            placeholderGlyph.isHidden = false
            highlightBackdrop.alpha = 0
        }

        override func setHighlighted(_ highlighted: Bool, animated: Bool) {
            super.setHighlighted(highlighted, animated: animated)
            let apply = { self.highlightBackdrop.alpha = highlighted ? 1.0 : 0.0 }
            if animated {
                UIView.animate(withDuration: 0.16, animations: apply)
            } else {
                apply()
            }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            let hPad: CGFloat = min(32, max(24, contentView.bounds.width * 0.072))
            let side: CGFloat = 46
            highlightBackdrop.frame = contentView.bounds.insetBy(dx: hPad - 10, dy: 2)
            coverImageView.frame = CGRect(x: hPad, y: (contentView.bounds.height - side) * 0.5, width: side, height: side)
            placeholderGlyph.frame = coverImageView.bounds

            let iconW: CGFloat = 18
            chevronIcon.frame = CGRect(x: contentView.bounds.width - hPad - iconW, y: (contentView.bounds.height - iconW) * 0.5, width: iconW, height: iconW)

            let textX = coverImageView.frame.maxX + 12
            let textW = max(60, chevronIcon.frame.minX - textX - 10)
            titleLabel.frame = CGRect(x: textX, y: contentView.bounds.midY - 20, width: textW, height: 21)
            artistLabel.frame = CGRect(x: textX, y: contentView.bounds.midY + 1, width: textW, height: 18)
        }

        func configure(with track: KaraokeUpcomingTrackSnapshot) {
            titleLabel.text = track.title
            artistLabel.text = track.artist
            boundArtworkURL = track.artworkURL
            boundTrackId = track.trackId
            let cfg = UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
            let symbolName = track.isManuallyQueued ? "text.line.first.and.arrowtriangle.forward" : "play.fill"
            chevronIcon.image = UIImage(systemName: symbolName, withConfiguration: cfg)?.withRenderingMode(.alwaysTemplate)
            chevronIcon.tintColor = UIColor.white.withAlphaComponent(track.isManuallyQueued ? 0.68 : 0.32)

            if let cached = EeveeArtworkCache.shared.cachedImage(urlString: track.artworkURL, trackId: track.trackId) {
                coverImageView.image = cached
                placeholderGlyph.isHidden = true
                return
            }

            coverImageView.image = nil
            placeholderGlyph.isHidden = false
            let expectedURL = track.artworkURL
            let expectedTrackId = track.trackId
            EeveeArtworkCache.shared.loadImage(urlString: expectedURL, trackId: expectedTrackId) { [weak self] image in
                guard let self,
                      self.boundArtworkURL == expectedURL,
                      self.boundTrackId == expectedTrackId,
                      let image else { return }
                self.coverImageView.image = image
                self.placeholderGlyph.isHidden = true
            }
        }

        func retryFromCacheIfPlaceholder() {
            guard coverImageView.image == nil else { return }
            if let cached = EeveeArtworkCache.shared.cachedImage(urlString: boundArtworkURL, trackId: boundTrackId) {
                coverImageView.image = cached
                placeholderGlyph.isHidden = true
            }
        }
    }
}
