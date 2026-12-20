#pragma once

#include <qpa/qplatformintegration.h>
#include <qpa/qplatformscreen.h>
#include <qpa/qplatformwindow.h>
#include <qpa/qplatformbackingstore.h>
#include <qpa/qplatformfontdatabase.h>
#include <QtCore/QByteArray>
#include <QtCore/QRect>
#include <QtCore/QStringList>
#include <QtGui/QImage>
#include <QtGui/QTouchDevice>
#include <QtGui/QWindow>
#include <QtNetwork/QTcpSocket>
#include <QtCore/QEventLoop>
#include <QtCore/QTimer>
#include <QtCore/QPointer>
#include <QtCore/QList>

class QOhosIntegration;

class QOhosScreen : public QPlatformScreen
{
public:
    // The geometry is in device pixels, as QPlatformScreen expects; the device
    // pixel ratio tells Qt how large the GUI is in logical units, so it lays
    // out for the window size and paints at the surface resolution.
    explicit QOhosScreen(const QRect &deviceGeometry, qreal dpr);
    QRect geometry() const override { return m_geometry; }
    int depth() const override { return 32; }
    QImage::Format format() const override { return QImage::Format_ARGB32_Premultiplied; }
    QSizeF physicalSize() const override
    {
        return QSizeF(m_geometry.size()) / qreal(96.0) * qreal(25.4);
    }
    // Keep the DPI at the Qt base value: the scale factor comes from
    // QT_SCREEN_SCALE_FACTORS, and Qt then divides the reported DPI by it, so
    // fonts and layout scale together instead of the text growing twice.
    QDpi logicalDpi() const override { return QDpi(96, 96); }
    qreal devicePixelRatio() const override { return m_dpr; }
    qreal refreshRate() const override { return 60.0; }
    QString name() const override { return QStringLiteral("ohos"); }
    QPlatformCursor *cursor() const override { return nullptr; }
    void setGeometry(const QRect &geometry) { m_geometry = geometry; }

private:
    QRect m_geometry;
    qreal m_dpr = 1.0;
};

class QOhosWindow : public QPlatformWindow
{
public:
    QOhosWindow(QWindow *window, QOhosScreen *screen, QOhosIntegration *integration);
    void setGeometry(const QRect &rect) override;
    QRect geometry() const override { return m_geometry; }
    void setVisible(bool visible) override;

    void setWindowState(Qt::WindowStates state) override;
    void requestActivateWindow() override;
    bool setKeyboardGrabEnabled(bool grab) override { Q_UNUSED(grab) return true; }
    bool setMouseGrabEnabled(bool grab) override { Q_UNUSED(grab) return true; }
    void raise() override {}
    void setWindowTitle(const QString &title) override { Q_UNUSED(title) }
    WId winId() const override { return WId(this); }

private:
    QOhosIntegration *m_integration = nullptr;
    QOhosScreen *m_screen = nullptr;
    QRect m_geometry;
    Qt::WindowStates m_state;
    bool m_visible = false;
};

class QOhosBackingStore : public QPlatformBackingStore
{
public:
    QOhosBackingStore(QWindow *window, QOhosIntegration *integration);
    ~QOhosBackingStore() override;
    QPaintDevice *paintDevice() override;
    void flush(QWindow *window, const QRegion &region, const QPoint &offset) override;
    void resize(const QSize &size, const QRegion &staticContents) override;
    QWindow *window() const { return m_window; }
    const QImage &image() const { return m_image; }

private:
    QOhosIntegration *m_integration = nullptr;
    QWindow *m_window = nullptr;
    QImage m_image;
};

class QOhosBackingStore;

class QOhosIntegration : public QPlatformIntegration
{
public:
    explicit QOhosIntegration(const QStringList &parameters);
    ~QOhosIntegration() override;

    void initialize() override;
    bool hasCapability(Capability cap) const override;
    QPlatformWindow *createPlatformWindow(QWindow *window) const override;
    QPlatformBackingStore *createPlatformBackingStore(QWindow *window) const override;
    QAbstractEventDispatcher *createEventDispatcher() const override;
    QPlatformFontDatabase *fontDatabase() const override;

    void sendMessage(const QByteArray &message);
    void removeStore(QOhosBackingStore *store) { m_stores.removeAll(store); }
    // A window painted, moved, appeared or disappeared: the composite over
    // this area has to be rebuilt.
    void markDirty(const QRect &rect);
    void sendFrame(int x, int y, int w, int h, const uchar *data, int stride);
    // True when the previous snapshot has (almost) left the socket, i.e. the
    // viewer has consumed it.  Sending earlier only queues stale pixels and
    // adds input-to-display latency, but the stream must never stall: after
    // 250 ms the accumulated region is sent even if the socket is still busy.
    bool readyForSnapshot();
    int screenWidth() const;
    int screenHeight() const;

private:
    void onReadyRead();
    void handleMessage(quint8 type, const QByteArray &payload);
    QWindow *targetWindow(const QPointF &globalPos);
    void handleHello(const QByteArray &payload);
    void ensureTouchDevice();
    void dismissPopupOutside(const QPointF &globalPos);
    void compositeAndSend();
    void sendChangedRows(const QRect &area);

    QTcpSocket *m_socket = nullptr;
    QOhosScreen *m_screen = nullptr;
    QByteArray m_buffer;
    QEventLoop* m_handshakeLoop = nullptr;
    int m_port = 45678;
    QString m_host = QStringLiteral("127.0.0.1");
    double m_scaleX = 1.0;
    double m_scaleY = 1.0;
    qreal m_dpr = 1.0;
    Qt::MouseButtons m_buttons;
    QPointF m_lastPos;
    QWindow *m_window = nullptr;
    QList<QPointer<QWindow>> m_windows;
    QList<QOhosBackingStore *> m_stores;
    QWindow *m_lastTarget = nullptr;
    QTimer *m_flushTimer = nullptr;
    QTouchDevice *m_touchDevice = nullptr;
    qint64 m_lastFrameMs = 0;
    // One screen-sized composite of every visible window.  The viewer just
    // shows a framebuffer, so the z-order has to be resolved here; sending
    // each window's tiles independently let a full redraw of the main window
    // land after a dialog and wipe it out.
    QImage m_frame;
    QImage m_sent;
    QRegion m_dirty;
};
