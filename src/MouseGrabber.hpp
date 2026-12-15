#pragma once
#include <QQuickItem>
#include <QEvent>
#include <QMouseEvent>
#include <QHoverEvent>
#include <QPointer>

namespace wekde
{

class MouseGrabber : public QQuickItem {
    Q_OBJECT
    Q_PROPERTY(bool forceCapture READ forceCapture WRITE setForceCapture NOTIFY forceCaptureChanged)
    Q_PROPERTY(QQuickItem* target READ target WRITE setTarget NOTIFY targetChanged)

public:
    MouseGrabber(QQuickItem* parent = nullptr);
    virtual ~MouseGrabber() override {};

    bool        forceCapture() const;
    QQuickItem* target() const;

    void setForceCapture(bool);
    void setTarget(QQuickItem*);

    Q_INVOKABLE void sendEvent(QObject*, QEvent*);

protected:
    void mouseUngrabEvent() override;
    void mousePressEvent(QMouseEvent*) override;
    void mouseMoveEvent(QMouseEvent*) override;
    void mouseReleaseEvent(QMouseEvent*) override;
    void mouseDoubleClickEvent(QMouseEvent*) override;
    void hoverMoveEvent(QHoverEvent*) override;
    void itemChange(ItemChange, const ItemChangeData&) override;
    bool eventFilter(QObject*, QEvent*) override;

signals:
    void forceCaptureChanged();
    void targetChanged();

private:
    void sendMouseEvent(QMouseEvent*);
    void sendMouseEventFrom(QQuickItem* source, QMouseEvent*);
    void watchParent();
    void sendHoverEvent(QHoverEvent*);
    bool consumeParentForwarded(const QMouseEvent*);
    bool m_forceCapture { false };
    // Parent we observe for presses that never reach us (see eventFilter).
    QPointer<QQuickItem> m_watchedParent;
    // The press the parent filter already forwarded, so the
    // same event reaching our own handler is not forwarded twice. The event
    // address alone can be reused by a later delivery and the timestamp alone
    // can repeat, so both must match.
    const QEvent* m_parentForwardedEvent { nullptr };
    ulong         m_parentForwardedTimestamp { 0 };
    // True from a forwarded press until its release. Move and release from
    // the parent are only mirrored inside that window, otherwise a press that
    // an applet took and a grab that was stolen later would leak events.
    bool                 m_parentPressActive { false };
    QPointer<QQuickItem> m_target { nullptr };
    // Snapshot of m_target->acceptedMouseButtons() captured BEFORE the grabber
    // overwrites it with Qt::LeftButton. Restored on detach (target change or
    // null clear). NoButton matches the QQuickItem default, so a never-attached
    // grabber's cache is harmless.
    Qt::MouseButtons m_prevTargetButtons { Qt::NoButton };
};
} // namespace wekde
