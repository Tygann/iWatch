import SwiftUI

struct AccountAvatar: View {
    var localPhoto: Data? = nil
    var photoURL: URL? = nil
    let size: CGFloat

    var body: some View {
        Group {
            if let localPhoto, let image = UIImage(data: localPhoto) {
                Image(uiImage: image).resizable().scaledToFill()
            } else if let photoURL {
                AsyncImage(url: photoURL) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFill()
                    } else {
                        placeholder
                    }
                }
            } else {
                placeholder
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .accessibilityHidden(true)
    }

    private var placeholder: some View {
        Image(systemName: "person.crop.circle.fill")
            .resizable()
            .scaledToFit()
            .foregroundStyle(.secondary)
    }
}

/// Match the surrounding toolbar circle when the account has a saved photo.
struct AccountSettingsToolbarButton: View {
    @Environment(AppContainer.self) private var container
    @Environment(AppRouter.self) private var router

    var body: some View {
        if let photo = container.account.photo, let image = UIImage(data: photo) {
            settingsButton {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 44, height: 44)
                    .clipShape(Circle())
                    // Offset the native toolbar inset, as in Homestead.
                    .padding(-6)
                    .accessibilityHidden(true)
            }
            .buttonStyle(.plain)
        } else {
            settingsButton {
                Image(systemName: "person.crop.circle.fill")
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.primary, .clear)
                    .scaleEffect(1.5)
                    .accessibilityHidden(true)
            }
        }
    }

    private func settingsButton<Label: View>(@ViewBuilder label: () -> Label) -> some View {
        Button {
            router.isShowingSettings = true
        } label: {
            label()
        }
        .accessibilityLabel("Settings")
    }
}
