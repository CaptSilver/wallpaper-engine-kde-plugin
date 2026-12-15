#include "MouseGrabber.hpp"
#include <iostream>
#include <QLoggingCategory>
#include <QCoreApplication>
#include <QHoverEvent>
#include <QMouseEvent>
#include <QtGlobal>

using namespace wekde;

MouseGrabber::MouseGrabber(QQuickItem* parent): QQuickItem(parent) {
    setAcceptedMouseButtons(Qt::LeftButton);
    setAcceptHoverEvents(true);
    watchParent();
}

bool MouseGrabber::forceCapture() const { return m_forceCapture; }

QQuickItem* MouseGrabber::target() const { return m_target; }

void MouseGrabber::setForceCapture(bool value) {
    if (value == m_forceCapture) return;
    m_forceCapture = value;
    if (value) {
        grabMouse();
    } else {
        ungrabMouse();
    }
    Q_EMIT forceCaptureChanged();
}

void MouseGrabber::setTarget(QQuickItem* item) {
    if (item == m_target) return;
    // Restore the OLD target's accepted-button mask to whatever the QML
    // author set it to before the grabber attached. QPointer auto-nulls if
    // the underlying QQuickItem was destroyed, so the if-check is also a
    // dead-pointer guard.
    if (m_target) m_target->setAcceptedMouseButtons(m_prevTargetButtons);
    m_target = item;
    if (m_target) {
        // Snapshot BEFORE overwrite so a chain setTarget(A)->setTarget(B)->
        // setTarget(A) returns A and B to their original masks.
        m_prevTargetButtons = m_target->acceptedMouseButtons();
        m_target->setAcceptedMouseButtons(Qt::LeftButton);
    } else {
        m_prevTargetButtons = Qt::NoButton;
    }
    Q_EMIT targetChanged();
}

void MouseGrabber::mouseUngrabEvent() {
    if (m_forceCapture) grabMouse();
}

void MouseGrabber::sendEvent(QObject* target, QEvent* event) {
    QCoreApplication::sendEvent(target, event);
}

void MouseGrabber::sendMouseEvent(QMouseEvent* event) { sendMouseEventFrom(this, event); }

// `source` is the item whose coordinate space `event` is expressed in.
void MouseGrabber::sendMouseEventFrom(QQuickItem* source, QMouseEvent* event) {
    if (m_target) {
#if (QT_VERSION >= QT_VERSION_CHECK(6, 0, 0))
        QMouseEvent temp(event->type(),
                         m_target->mapFromItem(source, event->position()),
                         event->globalPosition(),
                         event->button(),
                         event->buttons(),
                         event->modifiers());
#else
        QMouseEvent temp(event->type(),
                         m_target->mapFromItem(source, event->localPos()),
                         event->screenPos(),
                         event->button(),
                         event->buttons(),
                         event->modifiers());
#endif
        QCoreApplication::sendEvent(m_target, &temp);
    }
}

void MouseGrabber::watchParent() {
    QQuickItem* parent = parentItem();
    if (parent == m_watchedParent) return;
    if (m_watchedParent) m_watchedParent->removeEventFilter(this);
    m_watchedParent = parent;
    if (parent) parent->installEventFilter(this);
}

void MouseGrabber::itemChange(ItemChange change, const ItemChangeData& value) {
    QQuickItem::itemChange(change, value);
    // watchParent() returns early unless the parent changed, so checking on
    // every change is cheap and needs no filter on the change type.
    watchParent();
}

// Plasma 6.8.4's desktop containment gives its AppletsLayout click focus. Qt
// then accepts the press after the layout's own handler, so the layout (our
// parent, which sits in front of us at z:-1) takes the grab and we never see
// press/move/release. Mirror the parent's mouse stream to the target instead,
// and never consume it: the desktop keeps its focus and edit-mode handling.
bool MouseGrabber::eventFilter(QObject* obj, QEvent* event) {
    if (obj != m_watchedParent) return false;
    switch (event->type()) {
    case QEvent::MouseButtonPress: {
        auto* me = static_cast<QMouseEvent*>(event);
        if (me->button() != Qt::LeftButton) break;
        // Without click focus the parent ignores this press and it falls
        // through to our own handler, which would forward it again.
        m_parentForwardedEvent     = me;
        m_parentForwardedTimestamp = me->timestamp();
        m_parentPressActive        = true;
        sendMouseEventFrom(m_watchedParent, me);
        break;
    }
    case QEvent::MouseButtonDblClick: {
        // Only ever delivered to the current grabber, so it reaches either the
        // parent or us, never both: no dedupe needed.
        auto* me = static_cast<QMouseEvent*>(event);
        if (me->button() == Qt::LeftButton && m_parentPressActive)
            sendMouseEventFrom(m_watchedParent, me);
        break;
    }
    case QEvent::MouseMove: {
        auto* me = static_cast<QMouseEvent*>(event);
        if (m_parentPressActive && (me->buttons() & Qt::LeftButton))
            sendMouseEventFrom(m_watchedParent, me);
        break;
    }
    case QEvent::MouseButtonRelease: {
        auto* me = static_cast<QMouseEvent*>(event);
        if (me->button() != Qt::LeftButton || ! m_parentPressActive) break;
        m_parentPressActive    = false;
        m_parentForwardedEvent = nullptr;
        sendMouseEventFrom(m_watchedParent, me);
        break;
    }
    default: break;
    }
    return false;
}

// True when the filter already forwarded this very event. Either way the
// marker is spent, and our own handlers take over the rest of the gesture:
// the parent no longer sees its moves and release.
bool MouseGrabber::consumeParentForwarded(const QMouseEvent* event) {
    const bool already =
        m_parentForwardedEvent == event && m_parentForwardedTimestamp == event->timestamp();
    m_parentForwardedEvent = nullptr;
    m_parentPressActive    = false;
    return already;
}

void MouseGrabber::sendHoverEvent(QHoverEvent* event) {
    if (m_target) {
#if (QT_VERSION >= QT_VERSION_CHECK(6, 0, 0))
        auto        newPos = mapToItem(m_target, event->position());
        QHoverEvent temp(event->type(),
                         newPos,
                         event->globalPosition(),
                         mapToItem(m_target, event->oldPosF()),
                         event->modifiers());
#else
        QHoverEvent temp(event->type(),
                         mapToItem(m_target, event->posF()),
                         mapToItem(m_target, event->oldPosF()),
                         event->modifiers());
#endif
        QCoreApplication::sendEvent(m_target, &temp);
    }
}

void MouseGrabber::mousePressEvent(QMouseEvent* event) {
    if (! consumeParentForwarded(event)) sendMouseEvent(event);
    // need accept press to receive release
    // this break long press on desktop
    event->accept();
}

void MouseGrabber::mouseMoveEvent(QMouseEvent* event) {
    sendMouseEvent(event);
    event->ignore();
}

void MouseGrabber::mouseReleaseEvent(QMouseEvent* event) {
    m_parentPressActive = false;
    sendMouseEvent(event);
    event->ignore();
}

void MouseGrabber::mouseDoubleClickEvent(QMouseEvent* event) {
    sendMouseEvent(event);
    event->ignore();
}

void MouseGrabber::hoverMoveEvent(QHoverEvent* event) {
    // Sample log once per ~120 hover events so we can tell from journalctl
    // whether hover is actually reaching the wallpaper.  Demoted from
    // qInfo to qDebug so the steady drip doesn't flood plasmashell logs
    // in normal operation; users debugging mouse-hook issues can enable
    // QT_LOGGING_RULES="*.debug=true" to re-enable.
    static int s_hover_log = 0;
    if (++s_hover_log % 120 == 1) {
#if (QT_VERSION >= QT_VERSION_CHECK(6, 0, 0))
        auto pos = event->position();
#else
        auto pos = event->posF();
#endif
        qDebug("[WEK] MouseGrabber::hoverMoveEvent pos=(%.1f,%.1f) target=%p",
               pos.x(),
               pos.y(),
               (void*)m_target);
    }
    sendHoverEvent(event);
    event->ignore();
}
