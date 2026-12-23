#include "PlaylistItemsModel.hpp"
#include "PlaylistManager.hpp"

namespace wekde
{

PlaylistItemsModel::PlaylistItemsModel(PlaylistManager* mgr, QString playlistId, QObject* parent)
    : QAbstractListModel(parent), m_mgr(mgr), m_playlistId(std::move(playlistId)) {}

int PlaylistItemsModel::rowCount(const QModelIndex& parent) const {
    if (parent.isValid()) return 0;
    if (! m_mgr) return 0;
    const auto* pl = m_mgr->findPlaylist(m_playlistId);
    return pl ? pl->items.size() : 0;
}

QVariant PlaylistItemsModel::data(const QModelIndex& index, int role) const {
    if (! m_mgr || ! index.isValid()) return {};
    const auto* pl = m_mgr->findPlaylist(m_playlistId);
    if (! pl) return {};
    const int row = index.row();
    if (row < 0 || row >= pl->items.size()) return {};
    const auto& it = pl->items[row];
    switch (role) {
    case WorkshopIdRole: return it.workshopId;
    }
    return {};
}

QHash<int, QByteArray> PlaylistItemsModel::roleNames() const {
    return {
        { WorkshopIdRole, "workshopId" },
    };
}

void PlaylistItemsModel::resetUnderlying() {
    beginResetModel();
    endResetModel();
}

void PlaylistItemsModel::beginInsertRow(int row) { beginInsertRows(QModelIndex(), row, row); }

void PlaylistItemsModel::endInsertRow() { endInsertRows(); }

void PlaylistItemsModel::beginRemoveRow(int row) { beginRemoveRows(QModelIndex(), row, row); }

void PlaylistItemsModel::endRemoveRow() { endRemoveRows(); }

void PlaylistItemsModel::beginMoveRow(int fromRow, int toRow) {
    // QAbstractItemModel::beginMoveRows wants destinationRow to be the row
    // AFTER the target for forward moves (fromRow < toRow), and toRow for
    // backward moves. Keeping the off-by-one here lets callers pass the
    // natural (from, to).
    const int dest = (fromRow < toRow) ? toRow + 1 : toRow;
    beginMoveRows(QModelIndex(), fromRow, fromRow, QModelIndex(), dest);
}

void PlaylistItemsModel::endMoveRow() { endMoveRows(); }

} // namespace wekde
