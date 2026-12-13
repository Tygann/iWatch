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

/// The Settings toolbar keeps its original symbol until the account has a usable photo.
struct AccountSettingsToolbarLabel: View {
    @Environment(AppContainer.self) private var container

    var body: some View {
        if let photo = container.account.photo, let image = UIImage(data: photo) {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: 26, height: 26)
                .clipShape(Circle())
                .accessibilityHidden(true)
        } else {
            Image(systemName: "person.crop.circle.fill")
                .symbolRenderingMode(.palette)
                .foregroundStyle(.primary, .clear)
                .scaleEffect(1.5)
                .accessibilityHidden(true)
        }
    }
}
