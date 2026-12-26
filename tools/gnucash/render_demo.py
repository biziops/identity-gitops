"""Render a native-engine synthetic fixture report; never accept customer data."""
import argparse
import html
import json
from fractions import Fraction
from pathlib import Path


def render(report):
    if report.get('demoOnly') is not True or report.get('nativeEngineReopened') is not True:
        raise ValueError('only a verified synthetic native-engine fixture can be rendered')
    e=html.escape
    balances={r['account']:Fraction(r['balance']) for r in report['accounts']}
    expected={'Compute Credit available':1080,'Compute Credit reserved':0,'Purchased service expense':100,'Published service income':-180,'GPU Credit available':250,'Infrastructure provision expense':Fraction(21,100)}
    if any(balances.get(k)!=v for k,v in expected.items()):
        raise ValueError('unexpected native fixture balances; update the preview before publication')
    accounts=''.join('<tr><td>'+e(r['account'])+'</td><td>'+e(r['unit'])+'</td><td class="num">'+e(r['balance'])+'</td></tr>' for r in report['accounts'])
    tx=[]
    for t in report['transactions']:
        legs=''.join('<tr><td>'+e(s['account'])+'</td><td class="num">'+e(str(Fraction(int(s['valueNumerator']),int(s['valueDenominator']))))+'</td></tr>' for s in t['splits'])
        tx.append('<details><summary><span>'+e(t['eventId'])+'</span> '+e(t['description'])+'</summary><table>'+legs+'</table><pre>'+e(json.dumps(t['metadata'],indent=2,ensure_ascii=False))+'</pre></details>')
    return '''<!doctype html><html lang="zh-CN"><meta charset="utf-8"><meta name="viewport" content="width=device-width"><title>biziops · GnuCash 原生账本示例</title><style>
    :root{font-family:system-ui,sans-serif;color:#152734;background:#f2f5f7}body{max-width:1080px;margin:40px auto;padding:0 24px}h1{font-size:32px;margin-bottom:8px}.note{color:#566775;line-height:1.7}.tag{display:inline-block;background:#ddeae4;padding:5px 12px;border-radius:20px;color:#246044}.cards{display:grid;grid-template-columns:repeat(auto-fit,minmax(220px,1fr));gap:16px;margin:26px 0}.card,section{background:white;border:1px solid #dce4e9;border-radius:12px;padding:22px}.value{font-size:30px;margin:10px 0}.unit{font-size:12px;color:#526777}table{border-collapse:collapse;width:100%;font-size:14px}td,th{border-bottom:1px solid #e7ecef;padding:12px;text-align:left}.num{text-align:right;font-variant-numeric:tabular-nums}section{margin:20px 0}details{padding:16px 0;border-bottom:1px solid #e3e9ed}summary{cursor:pointer;line-height:1.6}summary span{font-family:monospace;font-weight:bold;color:#16786b}pre{font-size:12px;overflow:auto;background:#f5f7fa;padding:15px}h2{font-size:20px}footer{padding:20px 0;color:#627480;font-size:13px}</style>
    <span class="tag">GnuCash 引擎创建并重新打开 · 示例数据</span><h1>看清每笔 Credit 的来去</h1><p class="note">这是可用 GnuCash 打开的原生 SQL 示例账本，不是你的实际交易历史。没有发生现金交易。不同币种分别核算。</p>
    <div class="cards"><div class="card">可用余额<div class="value">1,080</div><span class="unit">COMPUTE-CREDIT · 预留余额 0</span></div><div class="card">服务收支<div class="value">180 − 100 = 80</div><span class="unit">COMPUTE-CREDIT · 收入减退款后的支出</span></div><div class="card">独立 GPU 余额<div class="value">250</div><span class="unit">GPU-CREDIT · 本期服务收入 50</span></div><div class="card">基础设施估计成本<div class="value">0.21 USD</div><span class="unit">示例计提 · 原始估值 0.207792 USD · 尚未支付</span></div></div>
    <section><h2>账户与余额</h2><table><tr><th>账户</th><th>币种</th><th class="num">余额（借方为正）</th></tr>'''+accounts+'''</table></section><section><h2>交易与来源</h2><p class="note">点击交易展开借贷分录与模型、用量、退款和价格来源。收入、权益、应付账户在此按原始借贷符号展示。</p>'''+''.join(tx)+'''</section><footer>GnuCash 为本示例的实际记账引擎。现有线上账本尚未切换。成本估计不自动产生服务扣费，也不隐含 Credit 与 USD 的汇率。</footer></html>'''


if __name__=='__main__':
    p=argparse.ArgumentParser();p.add_argument('--report',type=Path,required=True);p.add_argument('--output',type=Path,required=True);a=p.parse_args()
    a.output.write_text(render(json.loads(a.report.read_text())))
