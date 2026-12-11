package main

import (
	"bytes"
	"context"
	"crypto/tls"
	"errors"
	"fmt"
	"mime"
	"net"
	"net/mail"
	"net/smtp"
	"strconv"
	"strings"
	"sync"
	"time"
)

type otpMail struct {
	To        string
	Code      string
	Service   string
	ExpiresAt time.Time
}

type otpMailSender interface {
	SendOTP(mail otpMail) error
}

type smtpOTPSender struct{}

var smtpSession struct {
	sync.Mutex
	client *smtp.Client
	conn   net.Conn
}

var otpSender otpMailSender = smtpOTPSender{}

func otpDeliveryMode() string {
	mode := strings.ToLower(strings.TrimSpace(emailDelivery))
	if mode != "" {
		return mode
	}
	if smtpHost != "" && smtpUsername != "" && smtpPassword != "" {
		return "smtp"
	}
	return "log"
}

func sendOTP(mail otpMail) error {
	switch otpDeliveryMode() {
	case "smtp":
		return otpSender.SendOTP(mail)
	case "log":
		return nil
	default:
		return fmt.Errorf("unsupported email delivery mode %q", emailDelivery)
	}
}

func (smtpOTPSender) SendOTP(mail otpMail) error {
	if smtpHost == "" || smtpUsername == "" || smtpPassword == "" {
		return errors.New("smtp delivery is not configured")
	}
	from := smtpFrom
	if from == "" {
		from = smtpUsername
	}
	if _, err := mailaddr(from); err != nil {
		return fmt.Errorf("invalid smtp from address: %w", err)
	}
	if _, err := mailaddr(mail.To); err != nil {
		return fmt.Errorf("invalid recipient address: %w", err)
	}
	addr := net.JoinHostPort(smtpHost, strconv.Itoa(smtpPort))
	msg := buildOTPMessage(from, mail)
	smtpSession.Lock()
	defer smtpSession.Unlock()
	deadline := time.Now().Add(smtpTimeout)
	if err := connectSMTP(addr, deadline); err != nil {
		return err
	}
	_ = smtpSession.conn.SetDeadline(deadline)
	c := smtpSession.client
	if err := c.Mail(from); err != nil {
		closeSMTP()
		return err
	}
	if err := c.Rcpt(mail.To); err != nil {
		closeSMTP()
		return err
	}
	w, err := c.Data()
	if err != nil {
		closeSMTP()
		return err
	}
	if _, err := w.Write(msg); err != nil {
		_ = w.Close()
		closeSMTP()
		return err
	}
	if err := w.Close(); err != nil {
		closeSMTP()
		return err
	}
	return nil
}

// The GoTrue HTTP hook has a five-second deadline. Establish and authenticate
// the SMTP session before serving requests, then reuse it across OTP messages.
func warmSMTP() error {
	if otpDeliveryMode() != "smtp" {
		return nil
	}
	smtpSession.Lock()
	defer smtpSession.Unlock()
	return connectSMTP(net.JoinHostPort(smtpHost, strconv.Itoa(smtpPort)), time.Now().Add(smtpTimeout))
}

// Keep the authenticated connection usable between infrequent login attempts.
// Feishu may close idle SMTP sessions without notifying the client.
func maintainSMTP() {
	if otpDeliveryMode() != "smtp" {
		return
	}
	ticker := time.NewTicker(30 * time.Second)
	defer ticker.Stop()
	for range ticker.C {
		smtpSession.Lock()
		deadline := time.Now().Add(smtpTimeout)
		if smtpSession.client != nil {
			_ = smtpSession.conn.SetDeadline(deadline)
			if err := smtpSession.client.Noop(); err != nil {
				closeSMTP()
			}
		}
		if smtpSession.client == nil {
			_ = connectSMTP(net.JoinHostPort(smtpHost, strconv.Itoa(smtpPort)), deadline)
		}
		smtpSession.Unlock()
	}
}

func closeSMTP() {
	if smtpSession.client != nil {
		_ = smtpSession.client.Close()
	}
	smtpSession.client = nil
	smtpSession.conn = nil
}

func connectSMTP(addr string, deadline time.Time) error {
	if smtpSession.client != nil {
		return nil
	}
	c, conn, err := dialSMTP(addr, deadline)
	if err != nil {
		return err
	}
	_ = conn.SetDeadline(deadline)
	if err := c.Hello("re8ch.com"); err != nil {
		_ = c.Close()
		return err
	}
	if shouldStartTLS() {
		if ok, _ := c.Extension("STARTTLS"); !ok {
			_ = c.Close()
			return errors.New("smtp server does not advertise STARTTLS")
		}
		if err := c.StartTLS(&tls.Config{ServerName: smtpHost, MinVersion: tls.VersionTLS12}); err != nil {
			_ = c.Close()
			return err
		}
	}
	if ok, _ := c.Extension("AUTH"); !ok {
		_ = c.Close()
		return errors.New("smtp server does not advertise AUTH")
	}
	if err := c.Auth(smtp.PlainAuth("", smtpUsername, smtpPassword, smtpHost)); err != nil {
		_ = c.Close()
		return err
	}
	smtpSession.client, smtpSession.conn = c, conn
	return nil
}

func dialSMTP(addr string, deadline time.Time) (*smtp.Client, net.Conn, error) {
	if shouldDialTLS() {
		conn, err := tls.DialWithDialer(smtpDialer(), "tcp", addr, &tls.Config{ServerName: smtpHost, MinVersion: tls.VersionTLS12})
		if err != nil {
			return nil, nil, err
		}
		_ = conn.SetDeadline(deadline)
		client, err := smtp.NewClient(conn, smtpHost)
		if err != nil {
			_ = conn.Close()
		}
		return client, conn, err
	}
	conn, err := smtpDialer().Dial("tcp", addr)
	if err != nil {
		return nil, nil, err
	}
	_ = conn.SetDeadline(deadline)
	client, err := smtp.NewClient(conn, smtpHost)
	if err != nil {
		_ = conn.Close()
	}
	return client, conn, err
}

func smtpDialer() *net.Dialer {
	return &net.Dialer{
		Timeout: smtpTimeout,
		Resolver: &net.Resolver{
			PreferGo: true,
			Dial: func(ctx context.Context, network, address string) (net.Conn, error) {
				var lastErr error
				for _, server := range smtpDNSServers() {
					conn, err := (&net.Dialer{Timeout: 2 * time.Second}).DialContext(ctx, network, server)
					if err == nil {
						return conn, nil
					}
					lastErr = err
				}
				if lastErr != nil {
					return nil, lastErr
				}
				return nil, errors.New("no smtp dns servers configured")
			},
		},
	}
}

func smtpDNSServers() []string {
	raw := firstEnv("AUTH_SMTP_DNS_SERVERS", "SAAS_DNS_SERVERS", "MGR_RPC_DNS_SERVERS")
	if raw == "" {
		raw = "223.5.5.5:53,119.29.29.29:53,1.1.1.1:53"
	}
	var out []string
	for _, item := range strings.FieldsFunc(raw, func(r rune) bool { return r == ',' || r == ';' || r == ' ' }) {
		item = strings.TrimSpace(item)
		if item == "" {
			continue
		}
		if !strings.Contains(item, ":") {
			item += ":53"
		}
		out = append(out, item)
	}
	return out
}

func shouldDialTLS() bool {
	mode := strings.ToLower(strings.TrimSpace(smtpTLSMode))
	return mode == "ssl" || mode == "tls" || (mode == "auto" && smtpPort == 465)
}

func shouldStartTLS() bool {
	mode := strings.ToLower(strings.TrimSpace(smtpTLSMode))
	return mode == "starttls" || (mode == "auto" && smtpPort != 465)
}

func buildOTPMessage(from string, mail otpMail) []byte {
	fromHeader := from
	if smtpFromName != "" {
		fromHeader = (&mailaddrValue{Name: smtpFromName, Address: from}).String()
	}
	subjectName := "RE8CH Business verification code"
	if mail.Service == "RE8CH Auth" {
		subjectName = "RE8CH Auth verification code"
	}
	subject := mime.QEncoding.Encode("utf-8", subjectName)
	body := fmt.Sprintf(
		"Your RE8CH verification code is %s.\r\n\r\nIt expires at %s and is valid for the %s service.\r\nIf you did not request this code, you can ignore this email.\r\n",
		mail.Code,
		mail.ExpiresAt.Format(time.RFC3339),
		mail.Service,
	)
	var buf bytes.Buffer
	headers := map[string]string{
		"From":                      fromHeader,
		"To":                        mail.To,
		"Subject":                   subject,
		"Date":                      time.Now().Format(time.RFC1123Z),
		"Message-ID":                fmt.Sprintf("<%s@re8ch.com>", randomToken(18)),
		"MIME-Version":              "1.0",
		"Content-Type":              `text/plain; charset="utf-8"`,
		"Content-Transfer-Encoding": "8bit",
	}
	for _, key := range []string{"From", "To", "Subject", "Date", "Message-ID", "MIME-Version", "Content-Type", "Content-Transfer-Encoding"} {
		buf.WriteString(key)
		buf.WriteString(": ")
		buf.WriteString(headers[key])
		buf.WriteString("\r\n")
	}
	buf.WriteString("\r\n")
	buf.WriteString(body)
	return buf.Bytes()
}

type mailaddrValue mail.Address

func (m *mailaddrValue) String() string {
	addr := mail.Address{Name: m.Name, Address: m.Address}
	return addr.String()
}

func mailaddr(raw string) (*mail.Address, error) {
	return mail.ParseAddress(strings.TrimSpace(raw))
}
